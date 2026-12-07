import Foundation

/// A conservative x86-64 to AArch64 block translator.
///
/// Only instructions whose guest-visible semantics are preserved without
/// changing x86 flags are emitted. Unsupported instructions stop at their
/// first byte so the caller can resume through the interpreter.
struct X86_64AOTTranslation: Codable, Equatable {
    enum StopReason: String, Codable {
        case endOfInput, unsupportedInstruction, truncatedInstruction
        case instructionLimit, outputLimit, inputLimit, invalidBudget
    }

    let machineCode: Data
    let guestBytesConsumed: Int
    let instructionCount: Int
    let stopReason: StopReason
    let fallbackOffset: Int?
    let fallbackOpcode: UInt8?

    var isComplete: Bool { stopReason == .endOfInput }
    var isCacheable: Bool { instructionCount > 0 && !machineCode.isEmpty }

    func isValid(for guestCode: Data, maximumOutputBytes: Int = 1_048_576) -> Bool {
        guard guestBytesConsumed >= 0, guestBytesConsumed <= guestCode.count,
              instructionCount >= 0, maximumOutputBytes >= 0,
              machineCode.count <= maximumOutputBytes,
              machineCode.count.isMultiple(of: 4),
              (instructionCount == 0) == machineCode.isEmpty else { return false }
        switch stopReason {
        case .endOfInput:
            return guestBytesConsumed == guestCode.count
                && fallbackOffset == nil && fallbackOpcode == nil
        case .unsupportedInstruction, .truncatedInstruction:
            guard fallbackOffset == guestBytesConsumed,
                  guestBytesConsumed < guestCode.count,
                  let fallbackOpcode else { return false }
            return fallbackOpcode == guestCode[guestCode.index(guestCode.startIndex,
                                                               offsetBy: guestBytesConsumed)]
        case .instructionLimit, .outputLimit, .inputLimit:
            return fallbackOffset == guestBytesConsumed
                && guestBytesConsumed < guestCode.count && fallbackOpcode == nil
        case .invalidBudget:
            return instructionCount == 0 && guestBytesConsumed == 0
                && fallbackOffset == nil && fallbackOpcode == nil
        }
    }
}

struct X86_64AOTTranslator {
    static let translatorIdentifier = "kenran-buto-aot-arm64"
    // Bump whenever emitted code or decoding semantics change.
    static let translatorVersion = "29"
    static let hostArchitecture = "arm64"
    static let cpuFeatures = ["armv8-a-baseline"]
    static let maximumX86InstructionLength = 15
    static let maximumInstructionBudget = 4096
    static let maximumOutputBudget = 1_048_576
    static let maximumGuestByteBudget = 65_536

    func translate(_ guestCode: Data,
                   guestRIP: UInt64? = nil,
                   maximumInstructions: Int = 4096,
                   maximumOutputBytes: Int = 1_048_576,
                   maximumGuestBytes: Int = 65_536) -> X86_64AOTTranslation {
        guard maximumInstructions > 0, maximumOutputBytes >= 4,
              maximumOutputBytes.isMultiple(of: 4), maximumGuestBytes > 0 else {
            return result([], consumed: 0, instructions: 0, reason: .invalidBudget)
        }

        // Callers cannot bypass the translator's resource limits by passing
        // Int.max or another oversized budget.
        let instructionBudget = min(maximumInstructions, Self.maximumInstructionBudget)
        let outputBudget = min(maximumOutputBytes, Self.maximumOutputBudget)
        let guestByteBudget = min(maximumGuestBytes, Self.maximumGuestByteBudget)
        return guestCode.withUnsafeBytes { raw in
            let inputCount = min(raw.count, guestByteBudget)
            let bytes = UnsafeBufferPointer(
                start: raw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                count: inputCount
            )
            return translate(bytes, guestCodeCount: raw.count, guestRIP: guestRIP,
                             maximumInstructions: instructionBudget,
                             maximumOutputBytes: outputBudget)
        }
    }

    private func translate(_ bytes: UnsafeBufferPointer<UInt8>,
                           guestCodeCount: Int, guestRIP: UInt64?,
                           maximumInstructions: Int,
                           maximumOutputBytes: Int) -> X86_64AOTTranslation {
        var cursor = 0
        var instructions = 0
        var output = [UInt32]()
        let inputCapacity = min(bytes.count, 4096)
        let instructionCapacity = min(maximumInstructions, 1024) * 5
        let reserveWords = min(maximumOutputBytes / 4, max(1, min(inputCapacity, instructionCapacity)))
        output.reserveCapacity(reserveWords)

        while cursor < bytes.count {
            if instructions >= maximumInstructions {
                return result(output, consumed: cursor, instructions: instructions,
                              reason: .instructionLimit, fallbackOffset: cursor)
            }

            let start = cursor
            var operandSizeOverride = false
            if cursor < bytes.count, bytes[cursor] == 0x66 {
                operandSizeOverride = true
                cursor += 1
            }
            var rex: UInt8 = 0
            while cursor < bytes.count, (0x40...0x4F).contains(bytes[cursor]) {
                rex = bytes[cursor]
                cursor += 1
                if cursor - start >= Self.maximumX86InstructionLength {
                    return fallback(output, consumed: start, instructions: instructions,
                                    reason: .unsupportedInstruction, opcode: bytes[start])
                }
            }

            guard cursor < bytes.count else {
                if bytes.count < guestCodeCount {
                    return result(output, consumed: start, instructions: instructions,
                                  reason: .inputLimit, fallbackOffset: start)
                }
                return fallback(output, consumed: start, instructions: instructions,
                                reason: .truncatedInstruction, opcode: bytes[start])
            }

            let opcode = bytes[cursor]
            cursor += 1
            var words = EncodedWords()
            if operandSizeOverride && !(0x90...0x97).contains(opcode)
                && !(0xB0...0xB7).contains(opcode) && !(0xB8...0xBF).contains(opcode)
                && opcode != 0x86 && opcode != 0x87 && opcode != 0x88 && opcode != 0x8A
                && opcode != 0xC6 && opcode != 0xC7 && opcode != 0x89 && opcode != 0x8B
                && opcode != 0x63 && opcode != 0x0F && opcode != 0xF6 && opcode != 0xF7
                && opcode != 0x98 && opcode != 0x99 {
                return fallback(output, consumed: start, instructions: instructions,
                                reason: .unsupportedInstruction, opcode: bytes[start])
            }

            switch opcode {
            case 0x90...0x97:
                // 90 without REX.B is NOP; the REX.B form is XCHG RAX, r8.
                if opcode == 0x90 && (rex & 0x01) == 0 {
                    words.append(0xD503201F)
                } else {
                    let register = Int(opcode - 0x90) | ((rex & 0x01) != 0 ? 8 : 0)
                    let is64Bit = (rex & 0x08) != 0
                    words = operandSizeOverride && !is64Bit
                        ? Self.exchangeWordRegisters(0, register)
                        : Self.exchangeRegisters(0, register, is64Bit: is64Bit)
                }

            case 0xB0...0xB7:
                let registerField = Int(opcode - 0xB0)
                let usesHighByte = rex == 0 && registerField >= 4
                let register = usesHighByte
                    ? registerField - 4
                    : registerField | ((rex & 0x01) != 0 ? 8 : 0)
                let bitOffset = usesHighByte ? 8 : 0
                guard cursor - start <= Self.maximumX86InstructionLength - 1 else {
                    return fallback(output, consumed: start, instructions: instructions,
                                    reason: .unsupportedInstruction, opcode: bytes[start])
                }
                guard cursor < bytes.count else {
                    if bytes.count < guestCodeCount {
                        return result(output, consumed: start, instructions: instructions,
                                      reason: .inputLimit, fallbackOffset: start)
                    }
                    return fallback(output, consumed: start, instructions: instructions,
                                    reason: .truncatedInstruction, opcode: bytes[start])
                }
                let immediate = bytes[cursor]
                cursor += 1
                words.append(Self.moveWide(UInt16(immediate), register: 16, half: 0,
                                            is64Bit: true, keep: false))
                words.append(Self.insertByte(from: 16, into: register, bitOffset: bitOffset))
            case 0xB8...0xBF:
                let register = Int(opcode - 0xB8) | ((rex & 0x01) != 0 ? 8 : 0)
                let is64Bit = (rex & 0x08) != 0
                let is16Bit = operandSizeOverride && !is64Bit
                let immediateBytes = is64Bit ? 8 : (is16Bit ? 2 : 4)
                guard bytes.count - cursor >= immediateBytes else {
                    if bytes.count < guestCodeCount {
                        return result(output, consumed: start, instructions: instructions,
                                      reason: .inputLimit, fallbackOffset: start)
                    }
                    return fallback(output, consumed: start, instructions: instructions,
                                    reason: .truncatedInstruction, opcode: bytes[start])
                }
                // Enforce the architectural 15-byte limit across prefixes,
                // opcode and immediate, not just the prefix run.
                guard cursor - start <= Self.maximumX86InstructionLength - immediateBytes else {
                    return fallback(output, consumed: start, instructions: instructions,
                                    reason: .unsupportedInstruction, opcode: bytes[start])
                }
                var immediate: UInt64 = 0
                for index in 0..<immediateBytes {
                    immediate |= UInt64(bytes[cursor + index]) << (index * 8)
                }
                cursor += immediateBytes
                if is16Bit {
                    words.append(Self.moveWide(UInt16(truncatingIfNeeded: immediate),
                                                register: 16, half: 0, is64Bit: true, keep: false))
                    words.append(Self.insertWord(from: 16, into: register))
                } else {
                    words = Self.moveImmediate(immediate, to: register, is64Bit: is64Bit)
                }

            case 0xC6:
                // MOV r/m8, imm8. Only /0 register destinations are emitted.
                // Memory operands and REX.R group extensions remain interpreter side exits.
                guard cursor < bytes.count else {
                    if bytes.count < guestCodeCount {
                        return result(output, consumed: start, instructions: instructions,
                                      reason: .inputLimit, fallbackOffset: start)
                    }
                    return fallback(output, consumed: start, instructions: instructions,
                                    reason: .truncatedInstruction, opcode: bytes[start])
                }
                let modRM = bytes[cursor]
                cursor += 1
                guard modRM >> 6 == 0b11, ((modRM >> 3) & 0x07) == 0,
                      rex & 0x04 == 0 else {
                    return fallback(output, consumed: start, instructions: instructions,
                                    reason: .unsupportedInstruction, opcode: bytes[start])
                }
                let registerField = Int(modRM & 0x07)
                let usesHighByte = rex == 0 && registerField >= 4
                let register = usesHighByte
                    ? registerField - 4
                    : registerField | ((rex & 0x01) != 0 ? 8 : 0)
                let bitOffset = usesHighByte ? 8 : 0
                guard cursor - start <= Self.maximumX86InstructionLength - 1 else {
                    return fallback(output, consumed: start, instructions: instructions,
                                    reason: .unsupportedInstruction, opcode: bytes[start])
                }
                guard cursor < bytes.count else {
                    if bytes.count < guestCodeCount {
                        return result(output, consumed: start, instructions: instructions,
                                      reason: .inputLimit, fallbackOffset: start)
                    }
                    return fallback(output, consumed: start, instructions: instructions,
                                    reason: .truncatedInstruction, opcode: bytes[start])
                }
                let immediate = bytes[cursor]
                cursor += 1
                words.append(Self.moveWide(UInt16(immediate), register: 16, half: 0,
                                            is64Bit: true, keep: false))
                words.append(Self.insertByte(from: 16, into: register, bitOffset: bitOffset))

            case 0xC7:
                // MOV r/m32, imm32 and MOV r/m64, sign-extended imm32.
                // Only register destinations are emitted; memory operands and
                // non-/0 group extensions remain interpreter side exits.
                guard cursor < bytes.count else {
                    if bytes.count < guestCodeCount {
                        return result(output, consumed: start, instructions: instructions,
                                      reason: .inputLimit, fallbackOffset: start)
                    }
                    return fallback(output, consumed: start, instructions: instructions,
                                    reason: .truncatedInstruction, opcode: bytes[start])
                }
                let modRM = bytes[cursor]
                cursor += 1
                guard modRM >> 6 == 0b11, ((modRM >> 3) & 0x07) == 0,
                      rex & 0x04 == 0 else {
                    return fallback(output, consumed: start, instructions: instructions,
                                    reason: .unsupportedInstruction, opcode: bytes[start])
                }
                let register = Int(modRM & 0x07) | ((rex & 0x01) != 0 ? 8 : 0)
                let is64Bit = (rex & 0x08) != 0
                let is16Bit = operandSizeOverride && !is64Bit
                let immediateBytes = is16Bit ? 2 : 4
                guard cursor - start <= Self.maximumX86InstructionLength - immediateBytes else {
                    return fallback(output, consumed: start, instructions: instructions,
                                    reason: .unsupportedInstruction, opcode: bytes[start])
                }
                guard bytes.count - cursor >= immediateBytes else {
                    if bytes.count < guestCodeCount {
                        return result(output, consumed: start, instructions: instructions,
                                      reason: .inputLimit, fallbackOffset: start)
                    }
                    return fallback(output, consumed: start, instructions: instructions,
                                    reason: .truncatedInstruction, opcode: bytes[start])
                }
                var immediate: UInt64 = 0
                for index in 0..<immediateBytes {
                    immediate |= UInt64(bytes[cursor + index]) << (index * 8)
                }
                cursor += immediateBytes
                if is16Bit {
                    words.append(Self.moveWide(UInt16(truncatingIfNeeded: immediate),
                                                register: 16, half: 0, is64Bit: true, keep: false))
                    words.append(Self.insertWord(from: 16, into: register))
                } else {
                    let value = is64Bit
                        ? UInt64(bitPattern: Int64(Int32(truncatingIfNeeded: immediate)))
                        : immediate
                    words = Self.moveImmediate(value, to: register, is64Bit: is64Bit)
                }

            case 0x86:
                // Register-only byte XCHG; memory operands remain atomic interpreter side exits.
                guard cursor < bytes.count else {
                    if bytes.count < guestCodeCount {
                        return result(output, consumed: start, instructions: instructions,
                                      reason: .inputLimit, fallbackOffset: start)
                    }
                    return fallback(output, consumed: start, instructions: instructions,
                                    reason: .truncatedInstruction, opcode: bytes[start])
                }
                guard cursor - start < Self.maximumX86InstructionLength else {
                    return fallback(output, consumed: start, instructions: instructions,
                                    reason: .unsupportedInstruction, opcode: bytes[start])
                }
                let modRM = bytes[cursor]
                cursor += 1
                guard modRM >> 6 == 0b11 else {
                    return fallback(output, consumed: start, instructions: instructions,
                                    reason: .unsupportedInstruction, opcode: bytes[start])
                }
                let hasREX = rex != 0
                let regField = Int((modRM >> 3) & 0x07)
                let rmField = Int(modRM & 0x07)
                let reg = regField | ((rex & 0x04) != 0 ? 8 : 0)
                let rm = rmField | ((rex & 0x01) != 0 ? 8 : 0)
                let regByte = hasREX || regField < 4
                    ? (register: reg, bitOffset: 0)
                    : (register: regField - 4, bitOffset: 8)
                let rmByte = hasREX || rmField < 4
                    ? (register: rm, bitOffset: 0)
                    : (register: rmField - 4, bitOffset: 8)
                words = Self.exchangeByteRegisters(rmByte.register, leftBitOffset: rmByte.bitOffset,
                                                   regByte.register, rightBitOffset: regByte.bitOffset)

            case 0x87:
                // Only register operands are translated. Memory XCHG is implicitly locked.
                guard cursor < bytes.count else {
                    if bytes.count < guestCodeCount {
                        return result(output, consumed: start, instructions: instructions,
                                      reason: .inputLimit, fallbackOffset: start)
                    }
                    return fallback(output, consumed: start, instructions: instructions,
                                    reason: .truncatedInstruction, opcode: bytes[start])
                }
                guard cursor - start < Self.maximumX86InstructionLength else {
                    return fallback(output, consumed: start, instructions: instructions,
                                    reason: .unsupportedInstruction, opcode: bytes[start])
                }
                let modRM = bytes[cursor]
                cursor += 1
                guard modRM >> 6 == 0b11 else {
                    return fallback(output, consumed: start, instructions: instructions,
                                    reason: .unsupportedInstruction, opcode: bytes[start])
                }
                let left = Int(modRM & 0x07) | ((rex & 0x01) != 0 ? 8 : 0)
                let right = Int((modRM >> 3) & 0x07) | ((rex & 0x04) != 0 ? 8 : 0)
                let is64Bit = (rex & 0x08) != 0
                words = operandSizeOverride && !is64Bit
                    ? Self.exchangeWordRegisters(left, right)
                    : Self.exchangeRegisters(left, right, is64Bit: is64Bit)

            case 0x88, 0x8A:
                // Register-only byte MOV. Memory operands remain interpreter
                // side exits; byte writes preserve the other 56 destination bits.
                guard cursor < bytes.count else {
                    if bytes.count < guestCodeCount {
                        return result(output, consumed: start, instructions: instructions,
                                      reason: .inputLimit, fallbackOffset: start)
                    }
                    return fallback(output, consumed: start, instructions: instructions,
                                    reason: .truncatedInstruction, opcode: bytes[start])
                }
                guard cursor - start < Self.maximumX86InstructionLength else {
                    return fallback(output, consumed: start, instructions: instructions,
                                    reason: .unsupportedInstruction, opcode: bytes[start])
                }
                let modRM = bytes[cursor]
                cursor += 1
                guard modRM >> 6 == 0b11 else {
                    return fallback(output, consumed: start, instructions: instructions,
                                    reason: .unsupportedInstruction, opcode: bytes[start])
                }
                let hasREX = rex != 0
                let regField = Int((modRM >> 3) & 0x07)
                let rmField = Int(modRM & 0x07)
                let reg = regField | ((rex & 0x04) != 0 ? 8 : 0)
                let rm = rmField | ((rex & 0x01) != 0 ? 8 : 0)
                let regByte = hasREX || regField < 4
                    ? (register: reg, bitOffset: 0)
                    : (register: regField - 4, bitOffset: 8)
                let rmByte = hasREX || rmField < 4
                    ? (register: rm, bitOffset: 0)
                    : (register: rmField - 4, bitOffset: 8)
                let destination = opcode == 0x88 ? rmByte : regByte
                let source = opcode == 0x88 ? regByte : rmByte
                words.append(Self.extendRegister(source.register, to: 16,
                                                  sourceBits: 8, sourceLSB: source.bitOffset,
                                                  is64Bit: true, signExtend: false))
                words.append(Self.insertByte(from: 16, into: destination.register,
                                             bitOffset: destination.bitOffset))

            case 0x89, 0x8B:
                guard cursor < bytes.count else {
                    if bytes.count < guestCodeCount {
                        return result(output, consumed: start, instructions: instructions,
                                      reason: .inputLimit, fallbackOffset: start)
                    }
                    return fallback(output, consumed: start, instructions: instructions,
                                    reason: .truncatedInstruction, opcode: bytes[start])
                }
                guard cursor - start < Self.maximumX86InstructionLength else {
                    return fallback(output, consumed: start, instructions: instructions,
                                    reason: .unsupportedInstruction, opcode: bytes[start])
                }
                let modRM = bytes[cursor]
                cursor += 1
                let mode = modRM >> 6
                guard mode == 0b11 else {
                    return fallback(output, consumed: start, instructions: instructions,
                                    reason: .unsupportedInstruction, opcode: bytes[start])
                }
                let reg = Int((modRM >> 3) & 0x07) | ((rex & 0x04) != 0 ? 8 : 0)
                let rm = Int(modRM & 0x07) | ((rex & 0x01) != 0 ? 8 : 0)
                let destination = opcode == 0x89 ? rm : reg
                let source = opcode == 0x89 ? reg : rm
                let is64Bit = (rex & 0x08) != 0
                if operandSizeOverride && !is64Bit {
                    // A 16-bit MOV preserves the destination's upper 48 bits.
                    words.append(Self.insertWord(from: source, into: destination))
                } else {
                    words.append(Self.moveRegister(source, to: destination, is64Bit: is64Bit))
                }

            case 0x8D:
                // LEA computes an effective address without accessing guest memory or flags.
                // Large signed disp32 values are materialized in reserved x16; RIP-relative
                // forms require the guest RIP supplied by the block entry.
                guard cursor < bytes.count else {
                    if bytes.count < guestCodeCount {
                        return result(output, consumed: start, instructions: instructions,
                                      reason: .inputLimit, fallbackOffset: start)
                    }
                    return fallback(output, consumed: start, instructions: instructions,
                                    reason: .truncatedInstruction, opcode: bytes[start])
                }
                let modRM = bytes[cursor]
                cursor += 1
                let mode = modRM >> 6
                guard mode != 0b11 else {
                    return fallback(output, consumed: start, instructions: instructions,
                                    reason: .unsupportedInstruction, opcode: bytes[start])
                }

                let destination = Int((modRM >> 3) & 0x07) | ((rex & 0x04) != 0 ? 8 : 0)
                let rmField = modRM & 0x07
                var baseRegister: Int? = nil
                var indexRegister: Int? = nil
                var scale = 0
                var requiresDisplacement32 = false
                var ripRelative = false

                if rmField == 0x04 {
                    guard cursor < bytes.count else {
                        if bytes.count < guestCodeCount {
                            return result(output, consumed: start, instructions: instructions,
                                          reason: .inputLimit, fallbackOffset: start)
                        }
                        return fallback(output, consumed: start, instructions: instructions,
                                        reason: .truncatedInstruction, opcode: bytes[start])
                    }
                    let sib = bytes[cursor]
                    cursor += 1
                    scale = Int((sib >> 6) & 0x03)
                    let indexField = Int((sib >> 3) & 0x07)
                    let baseField = Int(sib & 0x07)
                    if indexField != 0x04 || (rex & 0x02) != 0 {
                        indexRegister = indexField | ((rex & 0x02) != 0 ? 8 : 0)
                    }
                    if mode == 0 && baseField == 0x05 {
                        requiresDisplacement32 = true
                    } else {
                        baseRegister = baseField | ((rex & 0x01) != 0 ? 8 : 0)
                    }
                } else if mode == 0 && rmField == 0x05 {
                    // ModRM mod=00/rm=101 is RIP-relative in 64-bit mode.
                    requiresDisplacement32 = true
                    ripRelative = true
                } else {
                    baseRegister = Int(rmField) | ((rex & 0x01) != 0 ? 8 : 0)
                }

                let displacementBytes = mode == 1 ? 1 : ((mode == 2 || requiresDisplacement32) ? 4 : 0)
                guard cursor - start <= Self.maximumX86InstructionLength - displacementBytes else {
                    return fallback(output, consumed: start, instructions: instructions,
                                    reason: .unsupportedInstruction, opcode: bytes[start])
                }
                var displacement: Int64 = 0
                if displacementBytes == 1 {
                    guard cursor < bytes.count else {
                        if bytes.count < guestCodeCount {
                            return result(output, consumed: start, instructions: instructions,
                                          reason: .inputLimit, fallbackOffset: start)
                        }
                        return fallback(output, consumed: start, instructions: instructions,
                                        reason: .truncatedInstruction, opcode: bytes[start])
                    }
                    displacement = Int64(Int8(bitPattern: bytes[cursor]))
                    cursor += 1
                } else if displacementBytes == 4 {
                    guard bytes.count - cursor >= 4 else {
                        if bytes.count < guestCodeCount {
                            return result(output, consumed: start, instructions: instructions,
                                          reason: .inputLimit, fallbackOffset: start)
                        }
                        return fallback(output, consumed: start, instructions: instructions,
                                        reason: .truncatedInstruction, opcode: bytes[start])
                    }
                    let raw = UInt32(bytes[cursor])
                        | (UInt32(bytes[cursor + 1]) << 8)
                        | (UInt32(bytes[cursor + 2]) << 16)
                        | (UInt32(bytes[cursor + 3]) << 24)
                    displacement = Int64(Int32(bitPattern: raw))
                    cursor += 4
                }
                guard cursor - start <= Self.maximumX86InstructionLength else {
                    return fallback(output, consumed: start, instructions: instructions,
                                    reason: .unsupportedInstruction, opcode: bytes[start])
                }

                let is64Bit = (rex & 0x08) != 0
                if ripRelative {
                    guard let guestRIP else {
                        return fallback(output, consumed: start, instructions: instructions,
                                        reason: .unsupportedInstruction, opcode: bytes[start])
                    }
                    // cursor is the total byte offset from the start of this block.
                    let nextRIP = guestRIP &+ UInt64(cursor)
                    let target = nextRIP &+ UInt64(bitPattern: displacement)
                    let value = is64Bit ? target : UInt64(UInt32(truncatingIfNeeded: target))
                    words = Self.moveImmediate(value, to: destination, is64Bit: is64Bit)
                } else {
                if let base = baseRegister, let index = indexRegister {
                    words.append(Self.addShiftedRegister(base, index, scale: scale,
                                                         to: destination, is64Bit: is64Bit))
                    if displacement != 0 {
                        words.append(contentsOf: Self.addDisplacement(
                            displacement, from: destination, to: destination, is64Bit: is64Bit
                        ))
                    }
                } else if let base = baseRegister {
                    if displacement == 0 {
                        words.append(Self.moveRegister(base, to: destination, is64Bit: is64Bit))
                    } else {
                        words.append(contentsOf: Self.addDisplacement(
                            displacement, from: base, to: destination, is64Bit: is64Bit
                        ))
                    }
                } else if let index = indexRegister {
                    words.append(Self.addShiftedRegister(31, index, scale: scale,
                                                         to: destination, is64Bit: is64Bit))
                    if displacement != 0 {
                        words.append(contentsOf: Self.addDisplacement(
                            displacement, from: destination, to: destination, is64Bit: is64Bit
                        ))
                    }
                } else {
                    // A no-base/no-index SIB form is a sign-extended disp32.
                    words = Self.moveImmediate(UInt64(bitPattern: displacement),
                                               to: destination, is64Bit: is64Bit)
                }
                }

            case 0x98:
                // CBW, CWDE and CDQE are flag-neutral accumulator sign extensions.
                let is64Bit = (rex & 0x08) != 0
                if is64Bit {
                    words.append(Self.extendRegister(0, to: 0, sourceBits: 32,
                        sourceLSB: 0, is64Bit: true, signExtend: true))
                } else if operandSizeOverride {
                    words.append(Self.extendRegister(0, to: 16, sourceBits: 8,
                        sourceLSB: 0, is64Bit: true, signExtend: true))
                    words.append(Self.insertWord(from: 16, into: 0))
                } else {
                    words.append(Self.extendRegister(0, to: 0, sourceBits: 16,
                        sourceLSB: 0, is64Bit: false, signExtend: true))
                }

            case 0x99:
                // CWD, CDQ and CQO sign-extend the accumulator into DX/EDX/RDX.
                let is64Bit = (rex & 0x08) != 0
                if is64Bit {
                    words.append(Self.arithmeticShiftRight(0, to: 2, shift: 63, is64Bit: true))
                } else if operandSizeOverride {
                    // CWD copies AX bit 15 into every bit of DX; higher RAX bits are irrelevant.
                    words.append(Self.extendRegister(0, to: 16, sourceBits: 1,
                        sourceLSB: 15, is64Bit: true, signExtend: true))
                    words.append(Self.insertWord(from: 16, into: 2))
                } else {
                    words.append(Self.arithmeticShiftRight(0, to: 2, shift: 31, is64Bit: false))
                }

            case 0x63:
                // MOVSXD register forms are flag-neutral at all operand widths:
                // 16-bit preserves upper bits, 32-bit zero-extends, and REX.W
                // sign-extends the low 32 bits to 64.
                guard cursor < bytes.count else {
                    if bytes.count < guestCodeCount {
                        return result(output, consumed: start, instructions: instructions,
                                      reason: .inputLimit, fallbackOffset: start)
                    }
                    return fallback(output, consumed: start, instructions: instructions,
                                    reason: .truncatedInstruction, opcode: bytes[start])
                }
                let modRM = bytes[cursor]
                cursor += 1
                guard modRM >> 6 == 0b11 else {
                    return fallback(output, consumed: start, instructions: instructions,
                                    reason: .unsupportedInstruction, opcode: bytes[start])
                }
                let destination = Int((modRM >> 3) & 0x07) | ((rex & 0x04) != 0 ? 8 : 0)
                let source = Int(modRM & 0x07) | ((rex & 0x01) != 0 ? 8 : 0)
                let is64Bit = (rex & 0x08) != 0
                if is64Bit {
                    words.append(Self.extendRegister(source, to: destination, sourceBits: 32,
                                                     sourceLSB: 0, is64Bit: true, signExtend: true))
                } else if operandSizeOverride {
                    words.append(Self.insertWord(from: source, into: destination))
                } else {
                    words.append(Self.moveRegister(source, to: destination, is64Bit: false))
                }

            case 0x0F:
                // BSWAP, register-only MOVZX/MOVSX and CMOVcc forms preserve x86 flags.
                // Memory operands and unrelated 0F opcodes remain interpreter side exits.
                guard cursor < bytes.count else {
                    if bytes.count < guestCodeCount {
                        return result(output, consumed: start, instructions: instructions,
                                      reason: .inputLimit, fallbackOffset: start)
                    }
                    return fallback(output, consumed: start, instructions: instructions,
                                    reason: .truncatedInstruction, opcode: bytes[start])
                }
                let secondOpcode = bytes[cursor]
                cursor += 1
                let is64Bit = (rex & 0x08) != 0
                if operandSizeOverride && !is64Bit
                    && secondOpcode != 0x1F && secondOpcode != 0xB6 && secondOpcode != 0xBE
                    && !(0x40...0x4F).contains(secondOpcode)
                    && !(0xC8...0xCF).contains(secondOpcode) {
                    return fallback(output, consumed: start, instructions: instructions,
                                    reason: .unsupportedInstruction, opcode: bytes[start])
                }
                if secondOpcode == 0x1F {
                    // Multi-byte NOP (0F 1F /0) consumes its complete addressing
                    // encoding but never evaluates or accesses the effective address.
                    guard cursor < bytes.count else {
                        if bytes.count < guestCodeCount {
                            return result(output, consumed: start, instructions: instructions,
                                          reason: .inputLimit, fallbackOffset: start)
                        }
                        return fallback(output, consumed: start, instructions: instructions,
                                        reason: .truncatedInstruction, opcode: bytes[start])
                    }
                    let modRM = bytes[cursor]
                    cursor += 1
                    guard ((modRM >> 3) & 0x07) == 0, (rex & 0x04) == 0 else {
                        return fallback(output, consumed: start, instructions: instructions,
                                        reason: .unsupportedInstruction, opcode: bytes[start])
                    }
                    let mod = Int(modRM >> 6)
                    let rm = Int(modRM & 0x07)
                    var displacementBytes = 0
                    if mod != 3 {
                        if rm == 4 {
                            guard cursor < bytes.count else {
                                if bytes.count < guestCodeCount {
                                    return result(output, consumed: start, instructions: instructions,
                                                  reason: .inputLimit, fallbackOffset: start)
                                }
                                return fallback(output, consumed: start, instructions: instructions,
                                                reason: .truncatedInstruction, opcode: bytes[start])
                            }
                            let sib = bytes[cursor]
                            cursor += 1
                            if mod == 0 && (sib & 0x07) == 5 {
                                displacementBytes = 4
                            }
                        } else if mod == 0 && rm == 5 {
                            displacementBytes = 4
                        }
                        if mod == 1 { displacementBytes = 1 }
                        if mod == 2 { displacementBytes = 4 }
                    }
                    guard cursor - start <= Self.maximumX86InstructionLength - displacementBytes else {
                        return fallback(output, consumed: start, instructions: instructions,
                                        reason: .unsupportedInstruction, opcode: bytes[start])
                    }
                    guard bytes.count - cursor >= displacementBytes else {
                        if bytes.count < guestCodeCount {
                            return result(output, consumed: start, instructions: instructions,
                                          reason: .inputLimit, fallbackOffset: start)
                        }
                        return fallback(output, consumed: start, instructions: instructions,
                                        reason: .truncatedInstruction, opcode: bytes[start])
                    }
                    cursor += displacementBytes
                    words.append(0xD503201F)
                } else if (0x40...0x4F).contains(secondOpcode) {
                    guard cursor - start < Self.maximumX86InstructionLength else {
                        return fallback(output, consumed: start, instructions: instructions,
                                        reason: .unsupportedInstruction, opcode: bytes[start])
                    }
                    guard cursor < bytes.count else {
                        if bytes.count < guestCodeCount {
                            return result(output, consumed: start, instructions: instructions,
                                          reason: .inputLimit, fallbackOffset: start)
                        }
                        return fallback(output, consumed: start, instructions: instructions,
                                        reason: .truncatedInstruction, opcode: bytes[start])
                    }
                    let modRM = bytes[cursor]
                    cursor += 1
                    guard modRM >> 6 == 0b11 else {
                        return fallback(output, consumed: start, instructions: instructions,
                                        reason: .unsupportedInstruction, opcode: bytes[start])
                    }
                    let destination = Int((modRM >> 3) & 0x07) | ((rex & 0x04) != 0 ? 8 : 0)
                    let source = Int(modRM & 0x07) | ((rex & 0x01) != 0 ? 8 : 0)
                    words = Self.conditionalMove(
                        source: source, destination: destination,
                        condition: Int(secondOpcode & 0x0F),
                        is64Bit: is64Bit, is16Bit: operandSizeOverride && !is64Bit
                    )
                } else if (0xC8...0xCF).contains(secondOpcode) {
                    let register = Int(secondOpcode - 0xC8) | ((rex & 0x01) != 0 ? 8 : 0)
                    words.append(Self.reverseBytes(register, is64Bit: (rex & 0x08) != 0))
                } else {
                    let sourceBits: Int
                    let signExtend: Bool
                    switch secondOpcode {
                    case 0xB6: sourceBits = 8; signExtend = false
                    case 0xB7: sourceBits = 16; signExtend = false
                    case 0xBE: sourceBits = 8; signExtend = true
                    case 0xBF: sourceBits = 16; signExtend = true
                    default:
                        return fallback(output, consumed: start, instructions: instructions,
                                        reason: .unsupportedInstruction, opcode: bytes[start])
                    }
                    guard cursor < bytes.count else {
                        if bytes.count < guestCodeCount {
                            return result(output, consumed: start, instructions: instructions,
                                          reason: .inputLimit, fallbackOffset: start)
                        }
                        return fallback(output, consumed: start, instructions: instructions,
                                        reason: .truncatedInstruction, opcode: bytes[start])
                    }
                    let modRM = bytes[cursor]
                    cursor += 1
                    guard modRM >> 6 == 0b11 else {
                        return fallback(output, consumed: start, instructions: instructions,
                                        reason: .unsupportedInstruction, opcode: bytes[start])
                    }
                    let destination = Int((modRM >> 3) & 0x07) | ((rex & 0x04) != 0 ? 8 : 0)
                    let sourceField = Int(modRM & 0x07)
                    let highByteRegister = rex == 0 && (4...7).contains(sourceField)
                    let source = highByteRegister
                        ? sourceField - 4
                        : sourceField | ((rex & 0x01) != 0 ? 8 : 0)
                    let sourceLSB = highByteRegister ? 8 : 0
                    if operandSizeOverride && !is64Bit {
                        // MOVZX/MOVSX r16,r/m8 writes only the low destination word.
                        words.append(Self.extendRegister(source, to: 16, sourceBits: sourceBits,
                                                         sourceLSB: sourceLSB, is64Bit: true,
                                                         signExtend: signExtend))
                        words.append(Self.insertWord(from: 16, into: destination))
                    } else {
                        words.append(Self.extendRegister(source, to: destination,
                                                         sourceBits: sourceBits, sourceLSB: sourceLSB,
                                                         is64Bit: is64Bit, signExtend: signExtend))
                    }
                }

            case 0xF6, 0xF7:
                // NOT is flag-neutral. Only register destinations and the /2
                // group extension are emitted; memory forms side-exit.
                guard cursor < bytes.count else {
                    if bytes.count < guestCodeCount {
                        return result(output, consumed: start, instructions: instructions,
                                      reason: .inputLimit, fallbackOffset: start)
                    }
                    return fallback(output, consumed: start, instructions: instructions,
                                    reason: .truncatedInstruction, opcode: bytes[start])
                }
                let modRM = bytes[cursor]
                cursor += 1
                guard modRM >> 6 == 0b11, ((modRM >> 3) & 0x07) == 2,
                      rex & 0x04 == 0 else {
                    return fallback(output, consumed: start, instructions: instructions,
                                    reason: .unsupportedInstruction, opcode: bytes[start])
                }
                let registerField = Int(modRM & 0x07)
                let register = registerField | ((rex & 0x01) != 0 ? 8 : 0)
                if opcode == 0xF6 {
                    let usesHighByte = rex == 0 && registerField >= 4
                    let destination = usesHighByte ? registerField - 4 : register
                    let bitOffset = usesHighByte ? 8 : 0
                    words.append(Self.extendRegister(destination, to: 16, sourceBits: 8,
                                                      sourceLSB: bitOffset, is64Bit: true,
                                                      signExtend: false))
                    words.append(Self.complementRegister(16, is64Bit: false))
                    words.append(Self.insertByte(from: 16, into: destination, bitOffset: bitOffset))
                } else {
                    let is64Bit = (rex & 0x08) != 0
                    let is16Bit = operandSizeOverride && !is64Bit
                    if is16Bit {
                        words.append(Self.extendRegister(register, to: 16, sourceBits: 16,
                                                          sourceLSB: 0, is64Bit: true,
                                                          signExtend: false))
                        words.append(Self.complementRegister(16, is64Bit: false))
                        words.append(Self.insertWord(from: 16, into: register))
                    } else {
                        words.append(Self.complementRegister(register, is64Bit: is64Bit))
                    }
                }

            case 0xF3:
                // PAUSE is a scheduling hint and ENDBR64 is a no-op because
                // the guest CPUID profile deliberately does not advertise CET.
                guard rex == 0, !operandSizeOverride else {
                    return fallback(output, consumed: start, instructions: instructions,
                                    reason: .unsupportedInstruction, opcode: bytes[start])
                }
                guard cursor < bytes.count else {
                    if bytes.count < guestCodeCount {
                        return result(output, consumed: start, instructions: instructions,
                                      reason: .inputLimit, fallbackOffset: start)
                    }
                    return fallback(output, consumed: start, instructions: instructions,
                                    reason: .truncatedInstruction, opcode: bytes[start])
                }
                if bytes[cursor] == 0x90 {
                    cursor += 1
                } else {
                    guard bytes[cursor] == 0x0F else {
                        return fallback(output, consumed: start, instructions: instructions,
                                        reason: .unsupportedInstruction, opcode: bytes[start])
                    }
                    guard cursor + 3 <= bytes.count else {
                        if bytes.count < guestCodeCount {
                            return result(output, consumed: start, instructions: instructions,
                                          reason: .inputLimit, fallbackOffset: start)
                        }
                        return fallback(output, consumed: start, instructions: instructions,
                                        reason: .truncatedInstruction, opcode: bytes[start])
                    }
                    guard bytes[cursor] == 0x0F, bytes[cursor + 1] == 0x1E,
                          bytes[cursor + 2] == 0xFA else {
                        return fallback(output, consumed: start, instructions: instructions,
                                        reason: .unsupportedInstruction, opcode: bytes[start])
                    }
                    cursor += 3
                }
                words.append(0xD503201F) // AArch64 NOP

            default:
                return fallback(output, consumed: start, instructions: instructions,
                                reason: .unsupportedInstruction, opcode: bytes[start])
            }

            guard cursor - start <= Self.maximumX86InstructionLength else {
                return fallback(output, consumed: start, instructions: instructions,
                                reason: .unsupportedInstruction, opcode: bytes[start])
            }
            let remainingOutputWords = maximumOutputBytes / MemoryLayout<UInt32>.size - output.count
            guard words.count <= remainingOutputWords else {
                return result(output, consumed: start, instructions: instructions,
                              reason: .outputLimit, fallbackOffset: start)
            }
            append(words.first, to: &output)
            if words.count > 1 { append(words.second, to: &output) }
            if words.count > 2 { append(words.third, to: &output) }
            if words.count > 3 { append(words.fourth, to: &output) }
            if words.count > 4 { append(words.fifth, to: &output) }
            if words.count > 5 { append(words.sixth, to: &output) }
            if words.count > 6 { append(words.seventh, to: &output) }
            if words.count > 7 { append(words.eighth, to: &output) }
            instructions += 1
        }

        if bytes.count < guestCodeCount {
            return result(output, consumed: cursor, instructions: instructions,
                          reason: .inputLimit, fallbackOffset: cursor)
        }
        return result(output, consumed: cursor, instructions: instructions, reason: .endOfInput)
    }

    private struct EncodedWords {
        var first: UInt32 = 0
        var second: UInt32 = 0
        var third: UInt32 = 0
        var fourth: UInt32 = 0
        var fifth: UInt32 = 0
        var sixth: UInt32 = 0
        var seventh: UInt32 = 0
        var eighth: UInt32 = 0
        var count = 0

        mutating func append(_ word: UInt32) {
            switch count {
            case 0: first = word
            case 1: second = word
            case 2: third = word
            case 3: fourth = word
            case 4: fifth = word
            case 5: sixth = word
            case 6: seventh = word
            case 7: eighth = word
            default: preconditionFailure("A translated instruction emitted more than eight words")
            }
            count += 1
        }
        mutating func append(contentsOf other: EncodedWords) {
            if other.count > 0 { append(other.first) }
            if other.count > 1 { append(other.second) }
            if other.count > 2 { append(other.third) }
            if other.count > 3 { append(other.fourth) }
            if other.count > 4 { append(other.fifth) }
            if other.count > 5 { append(other.sixth) }
            if other.count > 6 { append(other.seventh) }
            if other.count > 7 { append(other.eighth) }
        }
    }

    private func append(_ word: UInt32, to output: inout [UInt32]) {
        output.append(word.littleEndian)
    }

    private func fallback(_ code: [UInt32], consumed: Int, instructions: Int,
                          reason: X86_64AOTTranslation.StopReason, opcode: UInt8) -> X86_64AOTTranslation {
        result(code, consumed: consumed, instructions: instructions, reason: reason,
               fallbackOffset: consumed, fallbackOpcode: opcode)
    }

    private func result(_ code: [UInt32], consumed: Int, instructions: Int,
                        reason: X86_64AOTTranslation.StopReason,
                        fallbackOffset: Int? = nil,
                        fallbackOpcode: UInt8? = nil) -> X86_64AOTTranslation {
        X86_64AOTTranslation(machineCode: code.withUnsafeBytes { Data($0) }, guestBytesConsumed: consumed,
                             instructionCount: instructions, stopReason: reason,
                             fallbackOffset: fallbackOffset, fallbackOpcode: fallbackOpcode)
    }

    private static func moveImmediate(_ value: UInt64, to register: Int, is64Bit: Bool) -> EncodedWords {
        let highestHalf = is64Bit ? 3 : 1
        var firstHalf = 0
        for half in 0...highestHalf {
            if UInt16(truncatingIfNeeded: value >> (half * 16)) != 0 {
                firstHalf = half
                break
            }
        }

        var words = EncodedWords()
        let firstImmediate = UInt16(truncatingIfNeeded: value >> (firstHalf * 16))
        words.append(moveWide(firstImmediate, register: register, half: firstHalf,
                              is64Bit: is64Bit, keep: false))
        for half in 0...highestHalf where half != firstHalf {
            let chunk = UInt16(truncatingIfNeeded: value >> (half * 16))
            if chunk != 0 {
                words.append(moveWide(chunk, register: register, half: half,
                                      is64Bit: is64Bit, keep: true))
            }
        }
        return words
    }

    private static func moveWide(_ immediate: UInt16, register: Int, half: Int,
                                 is64Bit: Bool, keep: Bool) -> UInt32 {
        let base: UInt32 = is64Bit
            ? (keep ? 0xF2800000 : 0xD2800000)
            : (keep ? 0x72800000 : 0x52800000)
        return base | (UInt32(half) << 21) | (UInt32(immediate) << 5) | UInt32(register)
    }

    /// BFI Xd, Xn, #0, #16 preserves every guest register bit outside a word.
    private static func insertWord(from source: Int, into destination: Int) -> UInt32 {
        0xB3400000 | (UInt32(15) << 10) | (UInt32(source) << 5) | UInt32(destination)
    }

    /// BFI Xd, Xn, #lsb, #8 preserves every guest register bit outside the byte.
    private static func insertByte(from source: Int, into destination: Int, bitOffset: Int) -> UInt32 {
        let immr = UInt32((64 - bitOffset) & 0x3F)
        return 0xB3400000 | (immr << 16) | (UInt32(7) << 10)
            | (UInt32(source) << 5) | UInt32(destination)
    }

    /// EOR Xd, Xd, Xm, LSR #shift; used to isolate the differing byte with one scratch GPR.
    private static func xorShiftedRightRegister(_ source: Int, into destination: Int, shift: Int) -> UInt32 {
        0xCA400000 | (UInt32(shift) << 10) | (UInt32(source) << 16)
            | (UInt32(destination) << 5) | UInt32(destination)
    }

    /// EOR Xd, Xd, Xm, LSL #shift; preserves all guest bits outside the selected byte.
    private static func xorShiftedLeftRegister(_ source: Int, into destination: Int, shift: Int) -> UInt32 {
        0xCA000000 | (UInt32(shift) << 10) | (UInt32(source) << 16)
            | (UInt32(destination) << 5) | UInt32(destination)
    }

    private static func addShiftedRegister(_ base: Int, _ index: Int, scale: Int,
                                            to destination: Int, is64Bit: Bool) -> UInt32 {
        let opcode: UInt32 = is64Bit ? 0x8B000000 : 0x0B000000
        return opcode | (UInt32(index) << 16) | (UInt32(scale) << 10)
            | (UInt32(base) << 5) | UInt32(destination)
    }

    private static func addImmediate(_ source: Int, displacement: Int64,
                                     to destination: Int, is64Bit: Bool) -> UInt32 {
        let magnitude = UInt32(displacement < 0 ? -displacement : displacement)
        let opcode: UInt32
        if is64Bit {
            opcode = displacement < 0 ? 0xD1000000 : 0x91000000
        } else {
            opcode = displacement < 0 ? 0x51000000 : 0x11000000
        }
        return opcode | (magnitude << 10) | (UInt32(source) << 5) | UInt32(destination)
    }

    /// Adds a signed guest displacement without changing flags. Large constants
    /// use reserved x16 so LEA remains a single bounded AOT instruction.
    private static func addDisplacement(_ displacement: Int64, from source: Int,
                                        to destination: Int, is64Bit: Bool) -> EncodedWords {
        var words = EncodedWords()
        let magnitude = displacement < 0 ? -displacement : displacement
        if magnitude <= 4095 {
            words.append(addImmediate(source, displacement: displacement,
                                      to: destination, is64Bit: is64Bit))
        } else {
            if source != destination {
                words.append(moveRegister(source, to: destination, is64Bit: is64Bit))
            }
            words.append(contentsOf: moveImmediate(UInt64(bitPattern: displacement),
                                                   to: 16, is64Bit: is64Bit))
            words.append(addShiftedRegister(destination, 16, scale: 0,
                                            to: destination, is64Bit: is64Bit))
        }
        return words
    }

    /// MVN is the flag-neutral ORN alias with the zero register as its first operand.
    private static func complementRegister(_ register: Int, is64Bit: Bool) -> UInt32 {
        let opcode: UInt32 = is64Bit ? 0xAA2003E0 : 0x2A2003E0
        return opcode | (UInt32(register) << 16) | UInt32(register)
    }

    private static func moveRegister(_ source: Int, to destination: Int, is64Bit: Bool) -> UInt32 {
        let base: UInt32 = is64Bit ? 0xAA0003E0 : 0x2A0003E0
        return base | (UInt32(source) << 16) | UInt32(destination)
    }

    /// UBFM/SBFM implement register-only MOVZX/MOVSX/MOVSXD. A nonzero
    /// sourceLSB selects AH/CH/DH/BH when the instruction has no REX prefix.
    private static func extendRegister(_ source: Int, to destination: Int,
                                       sourceBits: Int, sourceLSB: Int,
                                       is64Bit: Bool, signExtend: Bool) -> UInt32 {
        let opcode: UInt32
        if signExtend {
            opcode = is64Bit ? 0x93400000 : 0x13000000
        } else {
            opcode = is64Bit ? 0xD3400000 : 0x53000000
        }
        let immr = UInt32(sourceLSB)
        let imms = UInt32(sourceLSB + sourceBits - 1)
        return opcode | (immr << 16) | (imms << 10)
            | (UInt32(source) << 5) | UInt32(destination)
    }

    /// BSWAP is flag-neutral and maps directly to AArch64 REV.

    /// Register-only CMOVcc reads guest RFLAGS at ABI offset 24.
    /// TBZ/TBNZ test CF/PF/ZF/SF/OF without changing guest or host flags.
    /// All branch targets are local to this instruction's emitted sequence.
    private static func conditionalMove(
        source: Int, destination: Int, condition: Int,
        is64Bit: Bool, is16Bit: Bool
    ) -> EncodedWords {
        var words = EncodedWords()
        if !is64Bit && !is16Bit {
            // Default 32-bit CMOV zero-extends its destination even when false.
            words.append(moveRegister(destination, to: destination, is64Bit: false))
        }
        words.append(0xF9400E30) // LDR X16, [X17, #24] (guest RFLAGS)
        switch condition {
        case 0x0: words.append(testBitBranch(11, whenSet: false, skipBytes: 8)) // O
        case 0x1: words.append(testBitBranch(11, whenSet: true, skipBytes: 8))  // NO
        case 0x2: words.append(testBitBranch(0, whenSet: false, skipBytes: 8))  // B/CF
        case 0x3: words.append(testBitBranch(0, whenSet: true, skipBytes: 8))   // AE/!CF
        case 0x4: words.append(testBitBranch(6, whenSet: false, skipBytes: 8))  // E/ZF
        case 0x5: words.append(testBitBranch(6, whenSet: true, skipBytes: 8))   // NE/!ZF
        case 0x6: // BE: CF || ZF
            words.append(testBitBranch(0, whenSet: true, skipBytes: 8))
            words.append(testBitBranch(6, whenSet: false, skipBytes: 8))
        case 0x7: // A: !CF && !ZF
            words.append(testBitBranch(0, whenSet: true, skipBytes: 12))
            words.append(testBitBranch(6, whenSet: true, skipBytes: 8))
        case 0x8: words.append(testBitBranch(7, whenSet: false, skipBytes: 8))  // S/SF
        case 0x9: words.append(testBitBranch(7, whenSet: true, skipBytes: 8))   // NS/!SF
        case 0xA: words.append(testBitBranch(2, whenSet: false, skipBytes: 8))  // P/PF
        case 0xB: words.append(testBitBranch(2, whenSet: true, skipBytes: 8))   // NP/!PF
        case 0xC: // L: SF != OF
            words.append(testBitBranch(7, whenSet: false, skipBytes: 12))
            words.append(testBitBranch(11, whenSet: true, skipBytes: 16))
            words.append(unconditionalBranch(8))
            words.append(testBitBranch(11, whenSet: false, skipBytes: 8))
        case 0xD: // GE: SF == OF
            words.append(testBitBranch(7, whenSet: false, skipBytes: 12))
            words.append(testBitBranch(11, whenSet: false, skipBytes: 16))
            words.append(unconditionalBranch(8))
            words.append(testBitBranch(11, whenSet: true, skipBytes: 8))
        case 0xE: // LE: ZF || (SF != OF)
            words.append(testBitBranch(6, whenSet: true, skipBytes: 20))
            words.append(testBitBranch(7, whenSet: false, skipBytes: 12))
            words.append(testBitBranch(11, whenSet: true, skipBytes: 16))
            words.append(unconditionalBranch(8))
            words.append(testBitBranch(11, whenSet: false, skipBytes: 8))
        case 0xF: // G: !ZF && (SF == OF)
            words.append(testBitBranch(6, whenSet: true, skipBytes: 24))
            words.append(testBitBranch(7, whenSet: false, skipBytes: 12))
            words.append(testBitBranch(11, whenSet: false, skipBytes: 16))
            words.append(unconditionalBranch(8))
            words.append(testBitBranch(11, whenSet: true, skipBytes: 8))
        default:
            preconditionFailure("CMOVcc condition must be in the range 0...15")
        }
        if is16Bit {
            words.append(insertWord(from: source, into: destination))
        } else {
            words.append(moveRegister(source, to: destination, is64Bit: is64Bit))
        }
        return words
    }

    private static func testBitBranch(_ bit: Int, whenSet: Bool, skipBytes: Int) -> UInt32 {
        precondition((0...31).contains(bit) && skipBytes >= 0 && skipBytes % 4 == 0)
        let opcode: UInt32 = whenSet ? 0x37000000 : 0x36000000 // TBNZ / TBZ
        return opcode | (UInt32(bit) << 19) | (UInt32(skipBytes / 4) << 5) | 16
    }

    private static func unconditionalBranch(_ byteOffset: Int) -> UInt32 {
        precondition(byteOffset >= 0 && byteOffset % 4 == 0)
        return 0x14000000 | UInt32(byteOffset / 4) // B, relative to this instruction
    }

    private static func reverseBytes(_ register: Int, is64Bit: Bool) -> UInt32 {
        let opcode: UInt32 = is64Bit ? 0xDAC00C00 : 0x5AC00800
        return opcode | (UInt32(register) << 5) | UInt32(register)
    }

    /// XCHG preserves guest flags. Three flag-neutral EOR operations swap
    /// the two guest registers without borrowing a non-guest host register.
    /// SBFM with the full sign-bit range implements x86 CDQ/CQO as ASR.
    private static func arithmeticShiftRight(_ source: Int, to destination: Int,
                                             shift: Int, is64Bit: Bool) -> UInt32 {
        let opcode: UInt32 = is64Bit ? 0x93400000 : 0x13000000
        let widthMask = UInt32(is64Bit ? 63 : 31)
        return opcode | (UInt32(shift) << 16) | (widthMask << 10)
            | (UInt32(source) << 5) | UInt32(destination)
    }

    /// XCHG r/m8,r8 swaps only the selected byte fields and preserves all other bits.
    /// x16 is the only translator scratch register; x17 carries the live guest-state pointer.
    private static func exchangeByteRegisters(_ left: Int, leftBitOffset: Int,
                                              _ right: Int, rightBitOffset: Int) -> EncodedWords {
        var words = EncodedWords()
        guard left != right || leftBitOffset != rightBitOffset else {
            words.append(0xD503201F)
            return words
        }
        words.append(extendRegister(left, to: 16, sourceBits: 8, sourceLSB: leftBitOffset,
                                    is64Bit: true, signExtend: false))
        words.append(xorShiftedRightRegister(right, into: 16, shift: rightBitOffset))
        words.append(extendRegister(16, to: 16, sourceBits: 8, sourceLSB: 0,
                                    is64Bit: true, signExtend: false))
        words.append(xorShiftedLeftRegister(16, into: left, shift: leftBitOffset))
        words.append(xorShiftedLeftRegister(16, into: right, shift: rightBitOffset))
        return words
    }

    /// XCHG r16,r16 swaps only the low word and preserves both upper 48-bit halves.
    /// x16 is reserved scratch in the generated-block ABI, not a guest GPR.
    private static func exchangeWordRegisters(_ left: Int, _ right: Int) -> EncodedWords {
        var words = EncodedWords()
        if left == right {
            words.append(insertWord(from: left, into: left))
            return words
        }
        words.append(extendRegister(left, to: 16, sourceBits: 16, sourceLSB: 0,
                                    is64Bit: true, signExtend: false))
        words.append(insertWord(from: right, into: left))
        words.append(insertWord(from: 16, into: right))
        return words
    }

    private static func exchangeRegisters(_ left: Int, _ right: Int, is64Bit: Bool) -> EncodedWords {
        var words = EncodedWords()
        guard left != right else {
            // A 32-bit XCHG with the same register still zero-extends the GPR.
            words.append(moveRegister(left, to: left, is64Bit: is64Bit))
            return words
        }
        let opcode: UInt32 = is64Bit ? 0xCA000000 : 0x4A000000
        let first = opcode | (UInt32(right) << 16) | (UInt32(left) << 5) | UInt32(left)
        let second = opcode | (UInt32(right) << 16) | (UInt32(left) << 5) | UInt32(right)
        words.append(first)
        words.append(second)
        words.append(first)
        return words
    }
}
