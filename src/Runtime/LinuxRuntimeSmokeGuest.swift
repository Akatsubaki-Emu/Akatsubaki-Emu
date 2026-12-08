// SPDX-License-Identifier: GPL-2.0-only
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

    static let sse2FallbackOutputText = "KENRAN_BUTO_SSE2_FALLBACK_OK\n"

    static func makeSSE2FallbackELF() -> Data {
        let output = Array(sse2FallbackOutputText.utf8)
        let fileSize = 0x1010
        let dataAddress: UInt64 = 0x401000
        let markerAddress: UInt64 = 0x400300
        var bytes = [UInt8](repeating: 0, count: fileSize)

        bytes.replaceSubrange(0..<16, with: [
            0x7F, 0x45, 0x4C, 0x46,
            0x02, 0x01, 0x01, 0x00,
            0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
        ])
        store16(2, at: 16, in: &bytes)
        store16(62, at: 18, in: &bytes)
        store32(1, at: 20, in: &bytes)
        store64(0x400200, at: 24, in: &bytes)
        store64(64, at: 32, in: &bytes)
        store16(64, at: 52, in: &bytes)
        store16(56, at: 54, in: &bytes)
        store16(2, at: 56, in: &bytes)
        store16(64, at: 58, in: &bytes)

        // RX code/marker segment.
        store32(1, at: 64, in: &bytes)
        store32(5, at: 68, in: &bytes)
        store64(0, at: 72, in: &bytes)
        store64(0x400000, at: 80, in: &bytes)
        store64(0, at: 88, in: &bytes)
        store64(0x1000, at: 96, in: &bytes)
        store64(0x1000, at: 104, in: &bytes)
        store64(0x1000, at: 112, in: &bytes)

        // RW data segment begins non-zero so the vector store has an observable effect.
        store32(1, at: 120, in: &bytes)
        store32(6, at: 124, in: &bytes)
        store64(0x1000, at: 128, in: &bytes)
        store64(dataAddress, at: 136, in: &bytes)
        store64(0, at: 144, in: &bytes)
        store64(16, at: 152, in: &bytes)
        store64(0x1000, at: 160, in: &bytes)
        store64(0x1000, at: 168, in: &bytes)

        func movImmediate(_ opcode: UInt8, _ value: UInt32) -> [UInt8] {
            [opcode] + (0..<4).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
        }
        func appendDisplacement(_ value: Int64, to code: inout [UInt8]) {
            precondition(value >= Int64(Int32.min) && value <= Int64(Int32.max))
            let bits = UInt32(bitPattern: Int32(value))
            for index in 0..<4 {
                code.append(UInt8(truncatingIfNeeded: bits >> (index * 8)))
            }
        }

        var code: [UInt8] = []
        code += [0x66, 0x0F, 0xEF, 0xC0] // pxor xmm0, xmm0.
        let storeStart = UInt64(0x400200 + code.count)
        code += [0xF3, 0x0F, 0x7F, 0x05] // movdqu [rip + disp32], xmm0.
        appendDisplacement(Int64(dataAddress) - Int64(storeStart + 8), to: &code)
        code += movImmediate(0xB8, 1) // write(1, marker, length).
        code += movImmediate(0xBF, 1)
        let leaStart = UInt64(0x400200 + code.count)
        code += [0x48, 0x8D, 0x35] // lea rsi, [rip + disp32].
        appendDisplacement(Int64(markerAddress) - Int64(leaStart + 7), to: &code)
        code += movImmediate(0xBA, UInt32(output.count))
        code += [0x0F, 0x05]
        code += movImmediate(0xB8, 60) // exit(0).
        code += [0x31, 0xFF, 0x0F, 0x05]

        bytes.replaceSubrange(0x200..<(0x200 + code.count), with: code)
        bytes.replaceSubrange(0x300..<(0x300 + output.count), with: output)
        bytes.replaceSubrange(0x1000..<0x1010, with: [UInt8](repeating: 0xA5, count: 16))
        return Data(bytes)
    }


    static func makeScalarSSEFallbackELF() -> Data {
        let fileSize = 0x1080
        let dataAddress: UInt64 = 0x401000
        let sourceA = (0..<16).map { UInt8(0x10 + $0) }
        let sourceB = (0..<16).map { UInt8(0x20 + $0) }
        let initialDestination = [UInt8](repeating: 0xA5, count: 16)
        let destinations: [UInt64] = stride(from: 0x20, to: 0x80, by: 0x10).map {
            dataAddress + UInt64($0)
        }
        var bytes = [UInt8](repeating: 0, count: fileSize)

        bytes.replaceSubrange(0..<16, with: [
            0x7F, 0x45, 0x4C, 0x46, 0x02, 0x01, 0x01, 0x00,
            0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
        ])
        store16(2, at: 16, in: &bytes)
        store16(62, at: 18, in: &bytes)
        store32(1, at: 20, in: &bytes)
        store64(0x400200, at: 24, in: &bytes)
        store64(64, at: 32, in: &bytes)
        store16(64, at: 52, in: &bytes)
        store16(56, at: 54, in: &bytes)
        store16(2, at: 56, in: &bytes)
        store16(64, at: 58, in: &bytes)

        // RX code/ELF page; keep executable guest pages non-writable for iOS W^X.
        store32(1, at: 64, in: &bytes)
        store32(5, at: 68, in: &bytes)
        store64(0, at: 72, in: &bytes)
        store64(0x400000, at: 80, in: &bytes)
        store64(0, at: 88, in: &bytes)
        store64(0x1000, at: 96, in: &bytes)
        store64(0x1000, at: 104, in: &bytes)
        store64(0x1000, at: 112, in: &bytes)

        // RW data page contains two source vectors and six sentinel destinations.
        store32(1, at: 120, in: &bytes)
        store32(6, at: 124, in: &bytes)
        store64(0x1000, at: 128, in: &bytes)
        store64(dataAddress, at: 136, in: &bytes)
        store64(0, at: 144, in: &bytes)
        store64(0x80, at: 152, in: &bytes)
        store64(0x1000, at: 160, in: &bytes)
        store64(0x1000, at: 168, in: &bytes)

        var data = [UInt8](repeating: 0, count: 0x80)
        data.replaceSubrange(0..<16, with: sourceA)
        data.replaceSubrange(0x10..<0x20, with: sourceB)
        for offset in stride(from: 0x20, to: 0x80, by: 0x10) {
            data.replaceSubrange(offset..<(offset + 16), with: initialDestination)
        }

        func appendDisplacement(_ value: Int64, to code: inout [UInt8]) {
            precondition(value >= Int64(Int32.min) && value <= Int64(Int32.max))
            let bits = UInt32(bitPattern: Int32(value))
            for index in 0..<4 {
                code.append(UInt8(truncatingIfNeeded: bits >> (index * 8)))
            }
        }
        func appendRIPRelative(_ opcode: [UInt8], target: UInt64, to code: inout [UInt8]) {
            let nextInstruction = UInt64(0x400200 + code.count + opcode.count + 4)
            code += opcode
            appendDisplacement(Int64(target) - Int64(nextInstruction), to: &code)
        }
        func movImmediate(_ opcode: UInt8, _ value: UInt32) -> [UInt8] {
            [opcode] + (0..<4).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
        }

        var code: [UInt8] = []
        // Register forms: scalar MOVSS merges the low 32 bits; MOVSD merges 64 bits.
        appendRIPRelative([0xF3, 0x0F, 0x6F, 0x05], target: dataAddress, to: &code)
        appendRIPRelative([0xF3, 0x0F, 0x6F, 0x0D], target: dataAddress + 0x10, to: &code)
        code += [0xF3, 0x0F, 0x10, 0xC1] // movss xmm0, xmm1
        appendRIPRelative([0xF3, 0x0F, 0x7F, 0x05], target: destinations[0], to: &code)
        appendRIPRelative([0xF3, 0x0F, 0x6F, 0x05], target: dataAddress, to: &code)
        code += [0xF2, 0x0F, 0x10, 0xC1] // movsd xmm0, xmm1
        appendRIPRelative([0xF3, 0x0F, 0x7F, 0x05], target: destinations[1], to: &code)

        // Memory loads zero the unused upper bits of the low 128-bit XMM register.
        appendRIPRelative([0xF3, 0x0F, 0x10, 0x05], target: dataAddress + 0x10, to: &code)
        appendRIPRelative([0xF3, 0x0F, 0x7F, 0x05], target: destinations[2], to: &code)
        appendRIPRelative([0xF2, 0x0F, 0x10, 0x05], target: dataAddress + 0x10, to: &code)
        appendRIPRelative([0xF3, 0x0F, 0x7F, 0x05], target: destinations[3], to: &code)

        // Scalar stores must leave bytes outside their exact 4- or 8-byte width intact.
        appendRIPRelative([0xF2, 0x0F, 0x10, 0x05], target: dataAddress + 0x10, to: &code)
        appendRIPRelative([0xF3, 0x0F, 0x11, 0x05], target: destinations[4], to: &code)
        appendRIPRelative([0xF3, 0x0F, 0x10, 0x05], target: dataAddress, to: &code)
        appendRIPRelative([0xF2, 0x0F, 0x11, 0x05], target: destinations[5], to: &code)
        code += movImmediate(0xB8, 60) // exit(0)
        code += [0x31, 0xFF, 0x0F, 0x05]
        precondition(code.count < 0x100, "Scalar SSE smoke code overlaps the ELF marker area")
        bytes.replaceSubrange(0x200..<(0x200 + code.count), with: code)
        bytes.replaceSubrange(0x1000..<0x1080, with: data)
        return Data(bytes)
    }


    static let packedSSE2FallbackOutputText = "KENRAN_BUTO_PACKED_SSE2_OK\n"

    static func makePackedSSE2FallbackELF() -> Data {
        let output = Array(packedSSE2FallbackOutputText.utf8)
        let fileSize = 0x1200
        let dataAddress: UInt64 = 0x401000
        let markerAddress: UInt64 = 0x400600
        let left = (0..<16).map { UInt8(0xF0 + $0) }
        let right: [UInt8] = [
            0x0F, 0x1E, 0x2D, 0x3C, 0xF4, 0xF5, 0xF6, 0xF7,
            0x87, 0x96, 0xA5, 0xB4, 0xFC, 0xFD, 0xFE, 0xFF
        ]
        let destinations: [UInt64] = stride(from: 0x20, to: 0x1D0, by: 0x10).map {
            dataAddress + UInt64($0)
        }
        var bytes = [UInt8](repeating: 0, count: fileSize)

        bytes.replaceSubrange(0..<16, with: [
            0x7F, 0x45, 0x4C, 0x46, 0x02, 0x01, 0x01, 0x00,
            0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
        ])
        store16(2, at: 16, in: &bytes)
        store16(62, at: 18, in: &bytes)
        store32(1, at: 20, in: &bytes)
        store64(0x400200, at: 24, in: &bytes)
        store64(64, at: 32, in: &bytes)
        store16(64, at: 52, in: &bytes)
        store16(56, at: 54, in: &bytes)
        store16(2, at: 56, in: &bytes)
        store16(64, at: 58, in: &bytes)

        // RX code/marker segment.
        store32(1, at: 64, in: &bytes)
        store32(5, at: 68, in: &bytes)
        store64(0, at: 72, in: &bytes)
        store64(0x400000, at: 80, in: &bytes)
        store64(0, at: 88, in: &bytes)
        store64(0x1000, at: 96, in: &bytes)
        store64(0x1000, at: 104, in: &bytes)
        store64(0x1000, at: 112, in: &bytes)

        // RW data segment contains two vectors and twenty-seven sentinel result slots.
        store32(1, at: 120, in: &bytes)
        store32(6, at: 124, in: &bytes)
        store64(0x1000, at: 128, in: &bytes)
        store64(dataAddress, at: 136, in: &bytes)
        store64(0, at: 144, in: &bytes)
        store64(0x200, at: 152, in: &bytes)
        store64(0x1000, at: 160, in: &bytes)
        store64(0x1000, at: 168, in: &bytes)

        func appendDisplacement(_ value: Int64, to code: inout [UInt8]) {
            precondition(value >= Int64(Int32.min) && value <= Int64(Int32.max))
            let bits = UInt32(bitPattern: Int32(value))
            for index in 0..<4 {
                code.append(UInt8(truncatingIfNeeded: bits >> (index * 8)))
            }
        }
        func appendRIPRelative(_ opcode: [UInt8], target: UInt64, to code: inout [UInt8]) {
            let nextInstruction = UInt64(0x400200 + code.count + opcode.count + 4)
            code += opcode
            appendDisplacement(Int64(target) - Int64(nextInstruction), to: &code)
        }
        func appendLoadXMM0(_ target: UInt64, to code: inout [UInt8]) {
            appendRIPRelative([0xF3, 0x0F, 0x6F, 0x05], target: target, to: &code)
        }
        func appendStoreXMM0(_ target: UInt64, to code: inout [UInt8]) {
            appendRIPRelative([0xF3, 0x0F, 0x7F, 0x05], target: target, to: &code)
        }
        func appendRegisterOperation(_ opcode: [UInt8], output: UInt64, to code: inout [UInt8]) {
            appendLoadXMM0(dataAddress, to: &code)
            code += opcode
            appendStoreXMM0(output, to: &code)
        }
        func appendMemoryOperation(
            _ opcode: [UInt8],
            source: UInt64,
            output: UInt64,
            to code: inout [UInt8]
        ) {
            appendLoadXMM0(dataAddress, to: &code)
            appendRIPRelative(opcode, target: source, to: &code)
            appendStoreXMM0(output, to: &code)
        }
        func movImmediate(_ opcode: UInt8, _ value: UInt32) -> [UInt8] {
            [opcode] + (0..<4).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
        }

        var data = [UInt8](repeating: 0xA5, count: 0x200)
        data.replaceSubrange(0..<16, with: left)
        data.replaceSubrange(0x10..<0x20, with: right)

        var code: [UInt8] = []
        appendRIPRelative([0xF3, 0x0F, 0x6F, 0x0D], target: dataAddress + 0x10, to: &code) // movdqu xmm1, [right]
        appendRegisterOperation([0x66, 0x0F, 0xDB, 0xC1], output: destinations[0], to: &code) // pand
        appendRegisterOperation([0x66, 0x0F, 0xDF, 0xC1], output: destinations[1], to: &code) // pandn
        appendRegisterOperation([0x66, 0x0F, 0xEB, 0xC1], output: destinations[2], to: &code) // por
        appendRegisterOperation([0x66, 0x0F, 0xD4, 0xC1], output: destinations[3], to: &code) // paddq
        appendRegisterOperation([0x66, 0x0F, 0xF8, 0xC1], output: destinations[4], to: &code) // psubb
        appendMemoryOperation([0x66, 0x0F, 0xFD, 0x05], source: dataAddress + 0x10, output: destinations[5], to: &code) // paddw
        appendMemoryOperation([0x66, 0x0F, 0xFA, 0x05], source: dataAddress + 0x10, output: destinations[6], to: &code) // psubd
        appendRegisterOperation([0x66, 0x0F, 0x70, 0xC1, 0x1B], output: destinations[7], to: &code) // pshufd
        appendRegisterOperation([0xF2, 0x0F, 0x70, 0xC1, 0x1B], output: destinations[8], to: &code) // pshuflw
        appendRegisterOperation([0xF3, 0x0F, 0x70, 0xC1, 0x1B], output: destinations[9], to: &code) // pshufhw
        appendRegisterOperation([0x66, 0x0F, 0x6C, 0xC1], output: destinations[10], to: &code) // punpcklqdq
        appendRegisterOperation([0x66, 0x0F, 0x6D, 0xC1], output: destinations[11], to: &code) // punpckhqdq
        appendRegisterOperation([0x66, 0x0F, 0x60, 0xC1], output: destinations[12], to: &code) // punpcklbw
        appendRegisterOperation([0x66, 0x0F, 0x68, 0xC1], output: destinations[13], to: &code) // punpckhbw
        appendRegisterOperation([0x66, 0x0F, 0x61, 0xC1], output: destinations[14], to: &code) // punpcklwd
        appendRegisterOperation([0x66, 0x0F, 0x69, 0xC1], output: destinations[15], to: &code) // punpckhwd
        appendRegisterOperation([0x66, 0x0F, 0x62, 0xC1], output: destinations[16], to: &code) // punpckldq
        appendRegisterOperation([0x66, 0x0F, 0x6A, 0xC1], output: destinations[17], to: &code) // punpckhdq
        appendRegisterOperation([0x66, 0x0F, 0x64, 0xC1], output: destinations[18], to: &code) // pcmpgtb
        appendRegisterOperation([0x66, 0x0F, 0x65, 0xC1], output: destinations[19], to: &code) // pcmpgtw
        appendRegisterOperation([0x66, 0x0F, 0x66, 0xC1], output: destinations[20], to: &code) // pcmpgtd
        appendRegisterOperation([0x66, 0x0F, 0x74, 0xC1], output: destinations[21], to: &code) // pcmpeqb
        appendRegisterOperation([0x66, 0x0F, 0x75, 0xC1], output: destinations[22], to: &code) // pcmpeqw
        appendRegisterOperation([0x66, 0x0F, 0x76, 0xC1], output: destinations[23], to: &code) // pcmpeqd
        appendRegisterOperation([0x66, 0x0F, 0x73, 0xF8, 0x03], output: destinations[24], to: &code) // pslldq 3
        appendRegisterOperation([0x66, 0x0F, 0x73, 0xD8, 0x05], output: destinations[25], to: &code) // psrldq 5
        code += [0x66, 0x0F, 0xD7, 0xC1] // pmovmskb eax, xmm1
        appendRIPRelative([0x89, 0x05], target: destinations[26], to: &code) // mov [rip+disp32], eax

        code += movImmediate(0xB8, 1) // write(1, marker, length).
        code += movImmediate(0xBF, 1)
        let leaStart = UInt64(0x400200 + code.count)
        code += [0x48, 0x8D, 0x35]
        appendDisplacement(Int64(markerAddress) - Int64(leaStart + 7), to: &code)
        code += movImmediate(0xBA, UInt32(output.count))
        code += [0x0F, 0x05]
        code += movImmediate(0xB8, 60) // exit(0).
        code += [0x31, 0xFF, 0x0F, 0x05]
        precondition(code.count < 0x400, "Packed SSE2 smoke code overlaps the marker area")

        bytes.replaceSubrange(0x200..<(0x200 + code.count), with: code)
        bytes.replaceSubrange(0x600..<(0x600 + output.count), with: output)
        bytes.replaceSubrange(0x1000..<0x1200, with: data)
        return Data(bytes)
    }

    static let atomicInstructionOutputText = "KENRAN_BUTO_ATOMIC_OK\n"

    static func makeAtomicInstructionELF() -> Data {
        let output = Array(atomicInstructionOutputText.utf8)
        let fileSize = 0x1100
        let dataAddress: UInt64 = 0x401000
        let markerAddress: UInt64 = 0x400300
        var bytes = [UInt8](repeating: 0, count: fileSize)

        bytes.replaceSubrange(0..<16, with: [
            0x7F, 0x45, 0x4C, 0x46, 0x02, 0x01, 0x01, 0x00,
            0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
        ])
        store16(2, at: 16, in: &bytes)
        store16(62, at: 18, in: &bytes)
        store32(1, at: 20, in: &bytes)
        store64(0x400200, at: 24, in: &bytes)
        store64(64, at: 32, in: &bytes)
        store16(64, at: 52, in: &bytes)
        store16(56, at: 54, in: &bytes)
        store16(2, at: 56, in: &bytes)
        store16(64, at: 58, in: &bytes)

        // RX code/marker page and a separate RW guest-data page.
        store32(1, at: 64, in: &bytes)
        store32(5, at: 68, in: &bytes)
        store64(0, at: 72, in: &bytes)
        store64(0x400000, at: 80, in: &bytes)
        store64(0, at: 88, in: &bytes)
        store64(0x1000, at: 96, in: &bytes)
        store64(0x1000, at: 104, in: &bytes)
        store64(0x1000, at: 112, in: &bytes)

        store32(1, at: 120, in: &bytes)
        store32(6, at: 124, in: &bytes)
        store64(0x1000, at: 128, in: &bytes)
        store64(dataAddress, at: 136, in: &bytes)
        store64(0, at: 144, in: &bytes)
        store64(0x100, at: 152, in: &bytes)
        store64(0x200, at: 160, in: &bytes)
        store64(0x1000, at: 168, in: &bytes)

        var data = [UInt8](repeating: 0, count: 0x100)
        store32(5, at: 0, in: &data)

        func appendDisplacement(_ value: Int64, to code: inout [UInt8]) {
            precondition(value >= Int64(Int32.min) && value <= Int64(Int32.max))
            let bits = UInt32(bitPattern: Int32(value))
            for index in 0..<4 {
                code.append(UInt8(truncatingIfNeeded: bits >> (index * 8)))
            }
        }
        func appendRIPRelative(_ opcode: [UInt8], target: UInt64, to code: inout [UInt8]) {
            let nextInstruction = UInt64(0x400200 + code.count + opcode.count + 4)
            code += opcode
            appendDisplacement(Int64(target) - Int64(nextInstruction), to: &code)
        }
        func movImmediate(_ opcode: UInt8, _ value: UInt32) -> [UInt8] {
            [opcode] + (0..<4).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
        }

        var code: [UInt8] = []
        code += movImmediate(0xB8, 5) // EAX = expected value.
        code += movImmediate(0xBB, 7) // EBX = replacement.
        appendRIPRelative([0xF0, 0x0F, 0xB1, 0x1D], target: dataAddress, to: &code) // lock cmpxchg [data], ebx.
        code += movImmediate(0xB9, 3) // ECX = addend.
        appendRIPRelative([0xF0, 0x0F, 0xC1, 0x0D], target: dataAddress, to: &code) // lock xadd [data], ecx.
        appendRIPRelative([0x89, 0x0D], target: dataAddress + 4, to: &code) // save old destination in ECX.
        appendRIPRelative([0x89, 0x05], target: dataAddress + 8, to: &code) // save successful CMPXCHG accumulator.

        code += movImmediate(0xB8, 0) // Force a mismatch.
        code += movImmediate(0xBB, 9)
        appendRIPRelative([0xF0, 0x0F, 0xB1, 0x1D], target: dataAddress, to: &code)
        appendRIPRelative([0x89, 0x05], target: dataAddress + 12, to: &code) // CMPXCHG returns old memory in EAX.
        appendRIPRelative([0x8B, 0x05], target: dataAddress, to: &code)
        appendRIPRelative([0x89, 0x05], target: dataAddress + 16, to: &code) // Save final memory value.

        code += movImmediate(0xB8, 1) // write(1, marker, length).
        code += movImmediate(0xBF, 1)
        let leaStart = UInt64(0x400200 + code.count)
        code += [0x48, 0x8D, 0x35]
        appendDisplacement(Int64(markerAddress) - Int64(leaStart + 7), to: &code)
        code += movImmediate(0xBA, UInt32(output.count))
        code += [0x0F, 0x05]
        code += movImmediate(0xB8, 60) // exit(0).
        code += [0x31, 0xFF, 0x0F, 0x05]
        precondition(code.count < 0x100, "Atomic smoke code overlaps its marker")

        bytes.replaceSubrange(0x200..<(0x200 + code.count), with: code)
        bytes.replaceSubrange(0x300..<(0x300 + output.count), with: output)
        bytes.replaceSubrange(0x1000..<0x1100, with: data)
        return Data(bytes)
    }


    static let signalDeliveryOutputText =
        "KENRAN_BUTO_SIGFPE_HANDLER_OK\n" +
        "KENRAN_BUTO_SIGSEGV_HANDLER_OK\n" +
        "KENRAN_BUTO_SIGSEGV_RETURN_OK\n" +
        "KENRAN_BUTO_SIGFPE_RETURN_OK\n"

    static func makeSignalDeliveryELF() -> Data {
        let fileSize = 0x2000
        let dataAddress: UInt64 = 0x401000
        let fpeHandlerAddress: UInt64 = 0x400500
        let segvHandlerAddress: UInt64 = 0x400580
        let restorerAddress: UInt64 = 0x400600
        let fpeHandlerMessage = Array("KENRAN_BUTO_SIGFPE_HANDLER_OK\n".utf8)
        let fpeReturnMessage = Array("KENRAN_BUTO_SIGFPE_RETURN_OK\n".utf8)
        let segvHandlerMessage = Array("KENRAN_BUTO_SIGSEGV_HANDLER_OK\n".utf8)
        let segvReturnMessage = Array("KENRAN_BUTO_SIGSEGV_RETURN_OK\n".utf8)
        let fpeHandlerMessageAddress: UInt32 = 0x401100
        let fpeReturnMessageAddress: UInt32 = 0x401140
        let segvHandlerMessageAddress: UInt32 = 0x401180
        let segvReturnMessageAddress: UInt32 = 0x4011C0
        let actionFlags: UInt64 = 0x0400_0004 // SA_RESTORER | SA_SIGINFO
        let segvActionFlags: UInt64 = actionFlags | 0x0800_0000 // SA_ONSTACK
        var bytes = [UInt8](repeating: 0, count: fileSize)

        bytes.replaceSubrange(0..<16, with: [
            0x7F, 0x45, 0x4C, 0x46, 0x02, 0x01, 0x01, 0x00,
            0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
        ])
        store16(2, at: 16, in: &bytes)
        store16(62, at: 18, in: &bytes)
        store32(1, at: 20, in: &bytes)
        store64(0x400200, at: 24, in: &bytes)
        store64(64, at: 32, in: &bytes)
        store16(64, at: 52, in: &bytes)
        store16(56, at: 54, in: &bytes)
        store16(2, at: 56, in: &bytes)
        store16(64, at: 58, in: &bytes)

        store32(1, at: 64, in: &bytes)
        store32(5, at: 68, in: &bytes)
        store64(0, at: 72, in: &bytes)
        store64(0x400000, at: 80, in: &bytes)
        store64(0, at: 88, in: &bytes)
        store64(0x1000, at: 96, in: &bytes)
        store64(0x1000, at: 104, in: &bytes)
        store64(0x1000, at: 112, in: &bytes)

        store32(1, at: 120, in: &bytes)
        store32(6, at: 124, in: &bytes)
        store64(0x1000, at: 128, in: &bytes)
        store64(dataAddress, at: 136, in: &bytes)
        store64(0, at: 144, in: &bytes)
        store64(0x1000, at: 152, in: &bytes)
        store64(0x1000, at: 160, in: &bytes)
        store64(0x1000, at: 168, in: &bytes)

        store64(fpeHandlerAddress, at: 0x1000, in: &bytes)
        store64(actionFlags, at: 0x1008, in: &bytes)
        store64(restorerAddress, at: 0x1010, in: &bytes)
        store64(0, at: 0x1018, in: &bytes)
        store64(segvHandlerAddress, at: 0x1020, in: &bytes)
        store64(segvActionFlags, at: 0x1028, in: &bytes)
        store64(restorerAddress, at: 0x1030, in: &bytes)
        store64(0, at: 0x1038, in: &bytes)
        store64(0, at: 0x1200, in: &bytes)
        store64(dataAddress + 0x800, at: 0x1240, in: &bytes)
        store32(0, at: 0x1248, in: &bytes)
        store64(0x800, at: 0x1250, in: &bytes)
        bytes.replaceSubrange(0x1100..<(0x1100 + fpeHandlerMessage.count), with: fpeHandlerMessage)
        bytes.replaceSubrange(0x1140..<(0x1140 + fpeReturnMessage.count), with: fpeReturnMessage)
        bytes.replaceSubrange(0x1180..<(0x1180 + segvHandlerMessage.count), with: segvHandlerMessage)
        bytes.replaceSubrange(0x11C0..<(0x11C0 + segvReturnMessage.count), with: segvReturnMessage)

        func movImmediate(_ opcode: UInt8, _ value: UInt32) -> [UInt8] {
            [opcode] + (0..<4).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
        }
        func appendWrite(_ address: UInt32, length: Int, to code: inout [UInt8]) {
            code += movImmediate(0xB8, 1)
            code += movImmediate(0xBF, 1)
            code += movImmediate(0xBE, address)
            code += movImmediate(0xBA, UInt32(length))
            code += [0x0F, 0x05]
        }
        func appendSavedRIP(_ address: UInt64, to code: inout [UInt8]) {
            code += [0x48, 0xC7, 0x82, 0xA8, 0x00, 0x00, 0x00]
            let value = UInt32(truncatingIfNeeded: address)
            for index in 0..<4 {
                code.append(UInt8(truncatingIfNeeded: value >> (index * 8)))
            }
        }

        var code: [UInt8] = []
        code += movImmediate(0xB8, 131)
        code += movImmediate(0xBF, UInt32(dataAddress + 0x240))
        code += [0x31, 0xF6, 0x0F, 0x05]
        code += movImmediate(0xB8, 13)
        code += movImmediate(0xBF, 8)
        code += movImmediate(0xBE, UInt32(dataAddress))
        code += [0x31, 0xD2, 0x41, 0xBA, 0x08, 0x00, 0x00, 0x00, 0x0F, 0x05]
        code += movImmediate(0xB8, 13)
        code += movImmediate(0xBF, 11)
        code += movImmediate(0xBE, UInt32(dataAddress + 32))
        code += [0x31, 0xD2, 0x41, 0xBA, 0x08, 0x00, 0x00, 0x00, 0x0F, 0x05]

        code += [0x31, 0xC9]
        code += movImmediate(0xB8, 1)
        code += [0x31, 0xD2, 0xF7, 0xF1]
        let afterFPEAddress = UInt64(0x400200 + code.count)
        appendWrite(fpeReturnMessageAddress, length: fpeReturnMessage.count, to: &code)
        code += movImmediate(0xB8, 60)
        code += [0x31, 0xFF, 0x0F, 0x05]
        precondition(code.count < 0x300, "Signal smoke main code overlaps signal handlers")

        var fpeHandler: [UInt8] = []
        appendSavedRIP(afterFPEAddress, to: &fpeHandler)
        appendWrite(fpeHandlerMessageAddress, length: fpeHandlerMessage.count, to: &fpeHandler)
        let nestedFaultAddress: UInt64 = 0x6000_0000_0000
        fpeHandler += [0x48, 0xB8]
        for index in 0..<8 {
            fpeHandler.append(UInt8(truncatingIfNeeded: nestedFaultAddress >> (index * 8)))
        }
        fpeHandler += [0x8B, 0x08]
        let afterNestedSEGVAddress = UInt64(0x400500 + fpeHandler.count)
        appendWrite(segvReturnMessageAddress, length: segvReturnMessage.count, to: &fpeHandler)
        fpeHandler.append(0xC3)

        var segvHandler: [UInt8] = []
        appendSavedRIP(afterNestedSEGVAddress, to: &segvHandler)
        segvHandler += [0x48, 0x89, 0xE0, 0x48, 0xA3]
        let signalStackPointerAddress = dataAddress + 0x200
        for index in 0..<8 {
            segvHandler.append(UInt8(truncatingIfNeeded: signalStackPointerAddress >> (index * 8)))
        }
        appendWrite(segvHandlerMessageAddress, length: segvHandlerMessage.count, to: &segvHandler)
        segvHandler.append(0xC3)
        let restorer = movImmediate(0xB8, 15) + [0x0F, 0x05]

        precondition(fpeHandler.count < 0x80 && segvHandler.count < 0x80,
                     "Signal handlers overlap their fixed code slots")
        bytes.replaceSubrange(0x200..<(0x200 + code.count), with: code)
        bytes.replaceSubrange(0x500..<(0x500 + fpeHandler.count), with: fpeHandler)
        bytes.replaceSubrange(0x580..<(0x580 + segvHandler.count), with: segvHandler)
        bytes.replaceSubrange(0x600..<(0x600 + restorer.count), with: restorer)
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
