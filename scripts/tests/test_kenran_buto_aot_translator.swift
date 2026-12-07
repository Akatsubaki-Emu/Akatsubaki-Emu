import Foundation

@main
struct KenranButoAOTTranslatorTests {
    static func word(_ data: Data, _ index: Int) -> UInt32 {
        let offset = index * 4
        precondition(offset >= 0 && data.count - offset >= 4)
        return UInt32(data[offset])
            | UInt32(data[offset + 1]) << 8
            | UInt32(data[offset + 2]) << 16
            | UInt32(data[offset + 3]) << 24
    }

    static func main() {
        let translator = X86_64AOTTranslator()

        // MOV EAX, 1; MOV R9, 0x1122334455667788; NOP
        let guest = Data([
            0xB8, 0x01, 0x00, 0x00, 0x00,
            0x49, 0xB9, 0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11,
            0x90
        ])
        let translated = translator.translate(guest)
        precondition(translated.isComplete)
        precondition(translated.isCacheable)
        precondition(translated.guestBytesConsumed == guest.count)
        precondition(translated.instructionCount == 3)
        precondition(word(translated.machineCode, 0) == 0x52800020) // MOVZ W0, #1
        precondition(word(translated.machineCode, 1) == 0xD28EF109) // MOVZ X9, #0x7788
        precondition(word(translated.machineCode, 2) == 0xF2AAACC9) // MOVK X9, #0x5566, LSL #16
        precondition(word(translated.machineCode, 3) == 0xF2C66889) // MOVK X9, #0x3344, LSL #32
        precondition(word(translated.machineCode, 4) == 0xF2E22449) // MOVK X9, #0x1122, LSL #48
        precondition(word(translated.machineCode, 5) == 0xD503201F) // NOP

        // MOV EAX, EBX and MOV RBX, RAX use register-only encodings.
        let registerMoves = translator.translate(Data([0x89, 0xD8, 0x48, 0x89, 0xC3]))
        precondition(registerMoves.isComplete)
        precondition(registerMoves.instructionCount == 2)
        precondition(word(registerMoves.machineCode, 0) == 0x2A0303E0) // ORR W0, WZR, W3
        precondition(word(registerMoves.machineCode, 1) == 0xAA0003E3) // ORR X3, XZR, X0

        // MOV r8, imm8 preserves the other 56 guest-register bits.
        let movALImmediate = translator.translate(Data([0xB0, 0x7F]))
        precondition(movALImmediate.isComplete && movALImmediate.guestBytesConsumed == 2
                     && movALImmediate.instructionCount == 1)
        precondition(word(movALImmediate.machineCode, 0) == 0xD2800FF0)
        precondition(word(movALImmediate.machineCode, 1) == 0xB3401E00)

        // Without REX, B4-B7 address AH/CH/DH/BH rather than SPL/BPL/SIL/DIL.
        let movAHImmediate = translator.translate(Data([0xB4, 0x80]))
        precondition(movAHImmediate.isComplete && movAHImmediate.guestBytesConsumed == 2)
        precondition(word(movAHImmediate.machineCode, 0) == 0xD2801010)
        precondition(word(movAHImmediate.machineCode, 1) == 0xB3781E00)
        let movBHImmediate = translator.translate(Data([0xB7, 0xFF]))
        precondition(movBHImmediate.isComplete && movBHImmediate.guestBytesConsumed == 2)
        precondition(word(movBHImmediate.machineCode, 0) == 0xD2801FF0)
        precondition(word(movBHImmediate.machineCode, 1) == 0xB3781E03)

        // Any REX prefix disables high-byte registers; REX.B extends the low-byte register.
        let movSPLImmediate = translator.translate(Data([0x40, 0xB4, 0x42]))
        precondition(movSPLImmediate.isComplete && movSPLImmediate.guestBytesConsumed == 3)
        precondition(word(movSPLImmediate.machineCode, 0) == 0xD2800850)
        precondition(word(movSPLImmediate.machineCode, 1) == 0xB3401E04)
        let movR12BImmediate = translator.translate(Data([0x41, 0xB4, 0x42]))
        precondition(movR12BImmediate.isComplete && movR12BImmediate.guestBytesConsumed == 3)
        precondition(word(movR12BImmediate.machineCode, 1) == 0xB3401E0C)
        let movR15BImmediate = translator.translate(Data([0x41, 0xB7, 0xAB]))
        precondition(movR15BImmediate.isComplete && movR15BImmediate.guestBytesConsumed == 3)
        precondition(word(movR15BImmediate.machineCode, 0) == 0xD2801570)
        precondition(word(movR15BImmediate.machineCode, 1) == 0xB3401E0F)
        let movREXRImmediate = translator.translate(Data([0x44, 0xB4, 0x42]))
        precondition(movREXRImmediate.isComplete && movREXRImmediate.guestBytesConsumed == 3)
        precondition(word(movREXRImmediate.machineCode, 1) == 0xB3401E04)

        // x86 instructions are at most 15 bytes: 13 redundant REX prefixes
        // plus MOV r8, imm8 is valid; one more prefix must side-exit.
        let movByteAtMaximumLength = translator.translate(
            Data([UInt8](repeating: 0x40, count: 13) + [0xB0, 0x7F])
        )
        precondition(movByteAtMaximumLength.isComplete)
        precondition(movByteAtMaximumLength.guestBytesConsumed == 15)
        precondition(movByteAtMaximumLength.instructionCount == 1)
        let movByteOverMaximumLength = translator.translate(
            Data([UInt8](repeating: 0x40, count: 14) + [0xB0, 0x7F])
        )
        precondition(movByteOverMaximumLength.stopReason == .unsupportedInstruction)
        precondition(movByteOverMaximumLength.guestBytesConsumed == 0)
        precondition(movByteOverMaximumLength.fallbackOpcode == 0x40)

        let movByteTruncated = translator.translate(Data([0xB0]))
        precondition(movByteTruncated.stopReason == .truncatedInstruction)
        precondition(movByteTruncated.guestBytesConsumed == 0)
        let movByteInputLimited = translator.translate(Data([0xB0, 0x7F]), maximumGuestBytes: 1)
        precondition(movByteInputLimited.stopReason == .inputLimit)
        precondition(movByteInputLimited.guestBytesConsumed == 0)
        let movByteOutputLimited = translator.translate(Data([0xB0, 0x7F]), maximumOutputBytes: 4)
        precondition(movByteOutputLimited.stopReason == .outputLimit)
        precondition(movByteOutputLimited.guestBytesConsumed == 0)
        let movByteThenUnsupported = translator.translate(Data([0xB0, 0x7F, 0x0F, 0x0B]))
        precondition(movByteThenUnsupported.stopReason == .unsupportedInstruction)
        precondition(movByteThenUnsupported.guestBytesConsumed == 2)
        precondition(movByteThenUnsupported.instructionCount == 1)
        precondition(movByteThenUnsupported.fallbackOpcode == 0x0F)

        // Register-only byte MOV supports low/high byte registers and REX extensions.
        let movALFromBL = translator.translate(Data([0x8A, 0xC3]))
        precondition(movALFromBL.isComplete && movALFromBL.instructionCount == 1)
        precondition(word(movALFromBL.machineCode, 0) == 0xD3401C70) // UBFM X16, X3, #0, #7 (UBFX X16, X3, #0, #8)
        precondition(word(movALFromBL.machineCode, 1) == 0xB3401E00) // BFI X0, X16, #0, #8

        let movAHFromBH = translator.translate(Data([0x8A, 0xE7]))
        precondition(movAHFromBH.isComplete && movAHFromBH.guestBytesConsumed == 2)
        precondition(word(movAHFromBH.machineCode, 0) == 0xD3483C70) // UBFM X16, X3, #8, #15
        precondition(word(movAHFromBH.machineCode, 1) == 0xB3781E00) // BFI X0, X16, #8, #8

        let movBLFromAH = translator.translate(Data([0x88, 0xE3]))
        precondition(movBLFromAH.isComplete && movBLFromAH.instructionCount == 1)
        precondition(word(movBLFromAH.machineCode, 0) == 0xD3483C10) // UBFM X16, X0, #8, #15
        precondition(word(movBLFromAH.machineCode, 1) == 0xB3401E03) // BFI X3, X16, #0, #8

        let movSPLFromR12B = translator.translate(Data([0x41, 0x8A, 0xE4]))
        precondition(movSPLFromR12B.isComplete && movSPLFromR12B.guestBytesConsumed == 3)
        precondition(word(movSPLFromR12B.machineCode, 0) == 0xD3401D90) // UBFM X16, X12, #0, #7
        precondition(word(movSPLFromR12B.machineCode, 1) == 0xB3401E04) // BFI X4, X16, #0, #8

        let movR12BFromAL = translator.translate(Data([0x44, 0x8A, 0xE0]))
        precondition(movR12BFromAL.isComplete && movR12BFromAL.guestBytesConsumed == 3)
        precondition(word(movR12BFromAL.machineCode, 0) == 0xD3401C10) // UBFM X16, X0, #0, #7
        precondition(word(movR12BFromAL.machineCode, 1) == 0xB3401E0C) // BFI X12, X16, #0, #8

        let movByteMemory = translator.translate(Data([0x8A, 0x00]))
        precondition(movByteMemory.stopReason == .unsupportedInstruction)
        precondition(movByteMemory.guestBytesConsumed == 0 && movByteMemory.fallbackOpcode == 0x8A)

        let movByteTruncatedModRM = translator.translate(Data([0x8A]))
        precondition(movByteTruncatedModRM.stopReason == .truncatedInstruction)
        precondition(movByteTruncatedModRM.guestBytesConsumed == 0)

        // C6 /0 MOV r/m8, imm8 preserves untouched destination bits.
        let movALC6Immediate = translator.translate(Data([0xC6, 0xC0, 0x7F]))
        precondition(movALC6Immediate.isComplete && movALC6Immediate.guestBytesConsumed == 3
                     && movALC6Immediate.instructionCount == 1)
        precondition(movALC6Immediate.machineCode == movALImmediate.machineCode)

        let movAHC6Immediate = translator.translate(Data([0xC6, 0xC4, 0x80]))
        precondition(movAHC6Immediate.isComplete && movAHC6Immediate.guestBytesConsumed == 3)
        precondition(movAHC6Immediate.machineCode == movAHImmediate.machineCode)

        // A REX prefix selects low-byte registers; REX.B extends the destination.
        let movSPLC6Immediate = translator.translate(Data([0x40, 0xC6, 0xC4, 0x42]))
        precondition(movSPLC6Immediate.isComplete && movSPLC6Immediate.guestBytesConsumed == 4)
        precondition(movSPLC6Immediate.machineCode == movSPLImmediate.machineCode)
        let movR12BC6Immediate = translator.translate(Data([0x41, 0xC6, 0xC4, 0x42]))
        precondition(movR12BC6Immediate.isComplete && movR12BC6Immediate.guestBytesConsumed == 4)
        precondition(movR12BC6Immediate.machineCode == movR12BImmediate.machineCode)

        let movC6Memory = translator.translate(Data([0xC6, 0x00, 0x7F]))
        precondition(movC6Memory.stopReason == .unsupportedInstruction)
        precondition(movC6Memory.guestBytesConsumed == 0 && movC6Memory.fallbackOpcode == 0xC6)
        let movC6OtherExtension = translator.translate(Data([0xC6, 0xC8, 0x7F]))
        precondition(movC6OtherExtension.stopReason == .unsupportedInstruction)
        precondition(movC6OtherExtension.guestBytesConsumed == 0)
        let movC6REXR = translator.translate(Data([0x44, 0xC6, 0xC0, 0x7F]))
        precondition(movC6REXR.stopReason == .unsupportedInstruction)
        precondition(movC6REXR.guestBytesConsumed == 0 && movC6REXR.fallbackOpcode == 0x44)

        let movC6TruncatedModRM = translator.translate(Data([0xC6]))
        precondition(movC6TruncatedModRM.stopReason == .truncatedInstruction)
        precondition(movC6TruncatedModRM.guestBytesConsumed == 0)
        let movC6TruncatedImmediate = translator.translate(Data([0xC6, 0xC0]))
        precondition(movC6TruncatedImmediate.stopReason == .truncatedInstruction)
        precondition(movC6TruncatedImmediate.guestBytesConsumed == 0)
        let movC6InputLimited = translator.translate(
            Data([0xC6, 0xC0, 0x7F]), maximumGuestBytes: 2
        )
        precondition(movC6InputLimited.stopReason == .inputLimit)
        precondition(movC6InputLimited.guestBytesConsumed == 0)
        let movC6OutputLimited = translator.translate(
            Data([0xC6, 0xC0, 0x7F]), maximumOutputBytes: 4
        )
        precondition(movC6OutputLimited.stopReason == .outputLimit)
        precondition(movC6OutputLimited.guestBytesConsumed == 0)

        let movC6AtMaximumLength = translator.translate(
            Data([UInt8](repeating: 0x40, count: 12) + [0xC6, 0xC0, 0x7F])
        )
        precondition(movC6AtMaximumLength.isComplete)
        precondition(movC6AtMaximumLength.guestBytesConsumed == 15)
        let movC6OverMaximumLength = translator.translate(
            Data([UInt8](repeating: 0x40, count: 13) + [0xC6, 0xC0, 0x7F])
        )
        precondition(movC6OverMaximumLength.stopReason == .unsupportedInstruction)
        precondition(movC6OverMaximumLength.guestBytesConsumed == 0)

        // F6/F7 /2 NOT preserves x86 flags and the unmodified destination bits.
        let notAL = translator.translate(Data([0xF6, 0xD0]))
        precondition(notAL.isComplete && notAL.instructionCount == 1)
        precondition(word(notAL.machineCode, 0) == 0xD3401C10) // UBFM X16, X0, #0, #7
        precondition(word(notAL.machineCode, 1) == 0x2A3003F0) // MVN W16, W16
        precondition(word(notAL.machineCode, 2) == 0xB3401E00) // BFI X0, X16, #0, #8

        let notAH = translator.translate(Data([0xF6, 0xD4]))
        precondition(notAH.isComplete && notAH.guestBytesConsumed == 2)
        precondition(word(notAH.machineCode, 0) == 0xD3483C10) // UBFM X16, X0, #8, #15
        precondition(word(notAH.machineCode, 1) == 0x2A3003F0)
        precondition(word(notAH.machineCode, 2) == 0xB3781E00) // BFI X0, X16, #8, #8

        let notSPL = translator.translate(Data([0x40, 0xF6, 0xD4]))
        precondition(notSPL.isComplete && notSPL.guestBytesConsumed == 3)
        precondition(word(notSPL.machineCode, 0) == 0xD3401C90) // UBFM X16, X4, #0, #7
        precondition(word(notSPL.machineCode, 2) == 0xB3401E04)

        let notEAX = translator.translate(Data([0xF7, 0xD0]))
        precondition(notEAX.isComplete && word(notEAX.machineCode, 0) == 0x2A2003E0) // MVN W0, W0
        let notR9 = translator.translate(Data([0x49, 0xF7, 0xD1]))
        precondition(notR9.isComplete && word(notR9.machineCode, 0) == 0xAA2903E9) // MVN X9, X9
        let notAX = translator.translate(Data([0x66, 0xF7, 0xD0]))
        precondition(notAX.isComplete && notAX.guestBytesConsumed == 3)
        precondition(word(notAX.machineCode, 0) == 0xD3403C10) // UBFM X16, X0, #0, #15
        precondition(word(notAX.machineCode, 1) == 0x2A3003F0)
        precondition(word(notAX.machineCode, 2) == 0xB3403E00) // BFI X0, X16, #0, #16

        let notMemory = translator.translate(Data([0xF7, 0x10]))
        precondition(notMemory.stopReason == .unsupportedInstruction)
        precondition(notMemory.guestBytesConsumed == 0 && notMemory.fallbackOpcode == 0xF7)
        let notOtherExtension = translator.translate(Data([0xF7, 0xD8]))
        precondition(notOtherExtension.stopReason == .unsupportedInstruction)
        precondition(notOtherExtension.guestBytesConsumed == 0)
        let notREXR = translator.translate(Data([0x44, 0xF7, 0xD0]))
        precondition(notREXR.stopReason == .unsupportedInstruction)
        precondition(notREXR.guestBytesConsumed == 0 && notREXR.fallbackOpcode == 0x44)
        let notTruncated = translator.translate(Data([0xF6]))
        precondition(notTruncated.stopReason == .truncatedInstruction)
        precondition(notTruncated.guestBytesConsumed == 0)

        // C7 /0 register-only immediates preserve x86 MOV width semantics.
        let movImmediate32 = translator.translate(Data([0xC7, 0xC0, 0x78, 0x56, 0x34, 0x12]))
        precondition(movImmediate32.isComplete && movImmediate32.guestBytesConsumed == 6)
        precondition(movImmediate32.instructionCount == 1)
        precondition(word(movImmediate32.machineCode, 0) == 0x528ACF00) // MOVZ W0, #0x5678
        precondition(word(movImmediate32.machineCode, 1) == 0x72A24680) // MOVK W0, #0x1234, LSL #16

        let movImmediate64 = translator.translate(Data([0x48, 0xC7, 0xC0, 0x00, 0x00, 0x00, 0x80]))
        precondition(movImmediate64.isComplete && movImmediate64.instructionCount == 1)
        precondition(word(movImmediate64.machineCode, 0) == 0xD2B00000) // MOVZ X0, #0x8000, LSL #16
        precondition(word(movImmediate64.machineCode, 1) == 0xF2DFFFE0) // MOVK X0, #0xFFFF, LSL #32
        precondition(word(movImmediate64.machineCode, 2) == 0xF2FFFFE0) // MOVK X0, #0xFFFF, LSL #48

        let movImmediateExtended = translator.translate(Data([0x41, 0xC7, 0xC0, 0x78, 0x56, 0x34, 0x12]))
        precondition(movImmediateExtended.isComplete && movImmediateExtended.instructionCount == 1)
        precondition(word(movImmediateExtended.machineCode, 0) == 0x528ACF08) // MOVZ W8, #0x5678
        precondition(word(movImmediateExtended.machineCode, 1) == 0x72A24688) // MOVK W8, #0x1234, LSL #16

        let movImmediateTruncated = translator.translate(Data([0xC7, 0xC0, 0x01, 0x02]))
        precondition(movImmediateTruncated.stopReason == .truncatedInstruction)
        precondition(movImmediateTruncated.guestBytesConsumed == 0)

        let movImmediateInputLimited = translator.translate(
            Data([0xC7, 0xC0, 0x01, 0x02, 0x03, 0x04]), maximumGuestBytes: 3
        )
        precondition(movImmediateInputLimited.stopReason == .inputLimit)
        precondition(movImmediateInputLimited.guestBytesConsumed == 0)

        let movImmediateMemory = translator.translate(Data([0xC7, 0x00, 0x01, 0x02, 0x03, 0x04]))
        precondition(movImmediateMemory.stopReason == .unsupportedInstruction)
        precondition(movImmediateMemory.guestBytesConsumed == 0)

        let movImmediateOtherExtension = translator.translate(Data([0xC7, 0xC8, 0x01, 0x02, 0x03, 0x04]))
        precondition(movImmediateOtherExtension.stopReason == .unsupportedInstruction)
        precondition(movImmediateOtherExtension.guestBytesConsumed == 0)

        // Operand-size override MOV preserves the destination's upper 48 bits.
        let movAXFromBX = translator.translate(Data([0x66, 0x89, 0xD8]))
        precondition(movAXFromBX.isComplete && movAXFromBX.guestBytesConsumed == 3)
        precondition(word(movAXFromBX.machineCode, 0) == 0xB3403C60) // BFI X0, X3, #0, #16

        let movAXFromBXReverse = translator.translate(Data([0x66, 0x8B, 0xC3]))
        precondition(movAXFromBXReverse.isComplete && movAXFromBXReverse.instructionCount == 1)
        precondition(word(movAXFromBXReverse.machineCode, 0) == 0xB3403C60)

        let movR9WFromR12W = translator.translate(Data([0x66, 0x45, 0x89, 0xE1]))
        precondition(movR9WFromR12W.isComplete && movR9WFromR12W.guestBytesConsumed == 4)
        precondition(word(movR9WFromR12W.machineCode, 0) == 0xB3403D89) // BFI X9, X12, #0, #16

        let movAXImmediate = translator.translate(Data([0x66, 0xB8, 0x34, 0x12]))
        precondition(movAXImmediate.isComplete && movAXImmediate.guestBytesConsumed == 4)
        precondition(word(movAXImmediate.machineCode, 0) == 0xD2824690) // MOVZ X16, #0x1234
        precondition(word(movAXImmediate.machineCode, 1) == 0xB3403E00) // BFI X0, X16, #0, #16

        let movAXC7Immediate = translator.translate(Data([0x66, 0xC7, 0xC0, 0x78, 0x56]))
        precondition(movAXC7Immediate.isComplete && movAXC7Immediate.guestBytesConsumed == 5)
        precondition(word(movAXC7Immediate.machineCode, 0) == 0xD28ACF10) // MOVZ X16, #0x5678
        precondition(word(movAXC7Immediate.machineCode, 1) == 0xB3403E00)

        // REX.W takes precedence over 66; memory forms side-exit, while register-only word XCHG is supported.
        let movRAXFromRBXWith66 = translator.translate(Data([0x66, 0x48, 0x89, 0xD8]))
        precondition(movRAXFromRBXWith66.isComplete && movRAXFromRBXWith66.guestBytesConsumed == 4)
        precondition(word(movRAXFromRBXWith66.machineCode, 0) == 0xAA0303E0)
        let movWordMemory = translator.translate(Data([0x66, 0x89, 0x18]))
        precondition(movWordMemory.stopReason == .unsupportedInstruction)
        precondition(movWordMemory.guestBytesConsumed == 0)
        let xchgWordSelf = translator.translate(Data([0x66, 0x87, 0xC0]))
        precondition(xchgWordSelf.isComplete && xchgWordSelf.guestBytesConsumed == 3)
        precondition(xchgWordSelf.instructionCount == 1)
        precondition(word(xchgWordSelf.machineCode, 0) == 0xB3403C00) // BFI X0, X0, #0, #16
        let movWordImmediateTruncated = translator.translate(Data([0x66, 0xB8, 0x34]))
        precondition(movWordImmediateTruncated.stopReason == .truncatedInstruction)
        precondition(movWordImmediateTruncated.guestBytesConsumed == 0)

        // Register-only byte-immediate MOV supports legacy high-byte and REX low-byte forms.
        let movALImmediateC6 = translator.translate(Data([0xC6, 0xC0, 0x7F]))
        precondition(movALImmediateC6.isComplete && movALImmediateC6.guestBytesConsumed == 3)
        precondition(word(movALImmediateC6.machineCode, 0) == 0xD2800FF0)
        precondition(word(movALImmediateC6.machineCode, 1) == 0xB3401E00)
        let movAHImmediateC6 = translator.translate(Data([0xC6, 0xC4, 0x80]))
        precondition(movAHImmediateC6.isComplete && movAHImmediateC6.guestBytesConsumed == 3)
        precondition(word(movAHImmediateC6.machineCode, 0) == 0xD2801010)
        precondition(word(movAHImmediateC6.machineCode, 1) == 0xB3781E00)
        let movR12BImmediateC6 = translator.translate(Data([0x41, 0xC6, 0xC4, 0x42]))
        precondition(movR12BImmediateC6.isComplete && movR12BImmediateC6.guestBytesConsumed == 4)
        precondition(word(movR12BImmediateC6.machineCode, 1) == 0xB3401E0C)
        let movByteImmediateMemoryC6 = translator.translate(Data([0xC6, 0x00, 0x7F]))
        precondition(movByteImmediateMemoryC6.stopReason == .unsupportedInstruction)
        precondition(movByteImmediateMemoryC6.guestBytesConsumed == 0)

        // 16-bit XCHG preserves the upper 48 bits of both guest registers.
        let xchgAXBX = translator.translate(Data([0x66, 0x87, 0xD8]))
        precondition(xchgAXBX.isComplete && xchgAXBX.guestBytesConsumed == 3)
        precondition(word(xchgAXBX.machineCode, 0) == 0xD3403C10) // UBFM X16, X0, #0, #15
        precondition(word(xchgAXBX.machineCode, 1) == 0xB3403C60) // BFI X0, X3, #0, #16
        precondition(word(xchgAXBX.machineCode, 2) == 0xB3403E03) // BFI X3, X16, #0, #16

        let xchgAXCXAccumulator = translator.translate(Data([0x66, 0x91]))
        precondition(xchgAXCXAccumulator.isComplete && xchgAXCXAccumulator.guestBytesConsumed == 2)
        precondition(word(xchgAXCXAccumulator.machineCode, 0) == 0xD3403C10)
        precondition(word(xchgAXCXAccumulator.machineCode, 1) == 0xB3403C20)
        precondition(word(xchgAXCXAccumulator.machineCode, 2) == 0xB3403E01)

        let xchgAXSelf = translator.translate(Data([0x66, 0x87, 0xC0]))
        precondition(xchgAXSelf.isComplete && xchgAXSelf.guestBytesConsumed == 3)
        precondition(word(xchgAXSelf.machineCode, 0) == 0xB3403C00)

        let xchgRAXRBXWith66 = translator.translate(Data([0x66, 0x48, 0x87, 0xD8]))
        precondition(xchgRAXRBXWith66.isComplete && xchgRAXRBXWith66.guestBytesConsumed == 4)
        precondition(xchgRAXRBXWith66.machineCode.count == 12)
        let xchgWordMemory = translator.translate(Data([0x66, 0x87, 0x18]))
        precondition(xchgWordMemory.stopReason == .unsupportedInstruction)
        precondition(xchgWordMemory.guestBytesConsumed == 0)

        let xchgByteALBL = translator.translate(Data([0x86, 0xC3]))
        precondition(xchgByteALBL.isComplete && xchgByteALBL.guestBytesConsumed == 2)
        precondition(xchgByteALBL.machineCode.count == 20)
        precondition(word(xchgByteALBL.machineCode, 0) == 0xD3401C70) // UBFX X16, X3, #0, #8
        precondition(word(xchgByteALBL.machineCode, 1) == 0xCA400210) // EOR X16, X16, X0, LSR #0
        precondition(word(xchgByteALBL.machineCode, 2) == 0xD3401E10) // UBFX X16, X16, #0, #8
        precondition(word(xchgByteALBL.machineCode, 3) == 0xCA100063) // EOR X3, X3, X16
        precondition(word(xchgByteALBL.machineCode, 4) == 0xCA100000) // EOR X0, X0, X16

        let xchgByteAHAL = translator.translate(Data([0x86, 0xE0]))
        precondition(xchgByteAHAL.isComplete && xchgByteAHAL.guestBytesConsumed == 2)
        precondition(word(xchgByteAHAL.machineCode, 0) == 0xD3401C10)
        precondition(word(xchgByteAHAL.machineCode, 1) == 0xCA402210) // EOR X16, X16, X0, LSR #8
        precondition(word(xchgByteAHAL.machineCode, 2) == 0xD3401E10)
        precondition(word(xchgByteAHAL.machineCode, 3) == 0xCA100000)
        precondition(word(xchgByteAHAL.machineCode, 4) == 0xCA102000) // EOR X0, X0, X16, LSL #8

        let xchgByteExtended = translator.translate(Data([0x45, 0x86, 0xC1]))
        precondition(xchgByteExtended.isComplete && xchgByteExtended.guestBytesConsumed == 3)
        precondition(word(xchgByteExtended.machineCode, 0) == 0xD3401D30) // UBFX X16, X9, #0, #8
        precondition(word(xchgByteExtended.machineCode, 1) == 0xCA480210) // EOR X16, X16, X8, LSR #0
        precondition(word(xchgByteExtended.machineCode, 3) == 0xCA100129) // EOR X9, X9, X16
        precondition(word(xchgByteExtended.machineCode, 4) == 0xCA100108) // EOR X8, X8, X16

        let xchgByteREXHigh = translator.translate(Data([0x40, 0x86, 0xE0]))
        precondition(xchgByteREXHigh.isComplete && xchgByteREXHigh.guestBytesConsumed == 3)
        precondition(word(xchgByteREXHigh.machineCode, 1) == 0xCA440210) // REX disables AH and selects SPL

        let xchgByteWithIgnored66 = translator.translate(Data([0x66, 0x86, 0xC3]))
        precondition(xchgByteWithIgnored66.isComplete && xchgByteWithIgnored66.guestBytesConsumed == 3)
        precondition(xchgByteWithIgnored66.machineCode == xchgByteALBL.machineCode)

        let xchgByteSelf = translator.translate(Data([0x86, 0xC0]))
        precondition(xchgByteSelf.isComplete && xchgByteSelf.instructionCount == 1)
        precondition(word(xchgByteSelf.machineCode, 0) == 0xD503201F)

        let xchgByteMemory = translator.translate(Data([0x86, 0x18]))
        precondition(xchgByteMemory.stopReason == .unsupportedInstruction)
        precondition(xchgByteMemory.guestBytesConsumed == 0)
        let xchgByteTruncated = translator.translate(Data([0x86]))
        precondition(xchgByteTruncated.stopReason == .truncatedInstruction)
        precondition(xchgByteTruncated.guestBytesConsumed == 0)
        let xchgByteOutputLimited = translator.translate(Data([0x86, 0xC3]), maximumOutputBytes: 16)
        precondition(xchgByteOutputLimited.stopReason == .outputLimit)
        precondition(xchgByteOutputLimited.guestBytesConsumed == 0)

        // LEA r64, [base + index*4 + disp8] emits flag-preserving AArch64 ADDs.
        let lea64Code = Data([0x48, 0x8D, 0x54, 0x88, 0x10])
        let lea64 = translator.translate(lea64Code)
        precondition(lea64.isComplete && lea64.guestBytesConsumed == 5 && lea64.instructionCount == 1)
        precondition(word(lea64.machineCode, 0) == 0x8B010802) // ADD X2, X0, X1, LSL #2
        precondition(word(lea64.machineCode, 1) == 0x91004042) // ADD X2, X2, #16

        let leaNegative = translator.translate(Data([0x48, 0x8D, 0x50, 0xF0]))
        precondition(leaNegative.isComplete && leaNegative.instructionCount == 1)
        precondition(word(leaNegative.machineCode, 0) == 0xD1004002) // SUB X2, X0, #16

        let lea32 = translator.translate(Data([0x8D, 0x54, 0x48, 0x10]))
        precondition(lea32.isComplete && lea32.instructionCount == 1)
        precondition(word(lea32.machineCode, 0) == 0x0B010402) // ADD W2, W0, W1, LSL #1
        precondition(word(lea32.machineCode, 1) == 0x11004042) // ADD W2, W2, #16

        let leaExtended = translator.translate(Data([0x4F, 0x8D, 0x54, 0x88, 0x10]))
        precondition(leaExtended.isComplete && leaExtended.instructionCount == 1)
        precondition(word(leaExtended.machineCode, 0) == 0x8B09090A) // ADD X10, X8, X9, LSL #2
        precondition(word(leaExtended.machineCode, 1) == 0x9100414A) // ADD X10, X10, #16

        let leaIndexOnly = translator.translate(Data([0x48, 0x8D, 0x14, 0x8D, 0x10, 0, 0, 0]))
        precondition(leaIndexOnly.isComplete && leaIndexOnly.instructionCount == 1)
        precondition(word(leaIndexOnly.machineCode, 0) == 0x8B010BE2) // ADD X2, XZR, X1, LSL #2
        precondition(word(leaIndexOnly.machineCode, 1) == 0x91004042)

        let leaAbsolute = translator.translate(Data([0x48, 0x8D, 0x14, 0x25, 0x00, 0x10, 0x00, 0x00]))
        precondition(leaAbsolute.isComplete && leaAbsolute.instructionCount == 1)
        precondition(word(leaAbsolute.machineCode, 0) == 0xD2820002) // MOVZ X2, #0x1000

        let leaRipRelativeBytes = Data([0x48, 0x8D, 0x35, 0xEF, 0x00, 0x00, 0x00])
        let leaRipRelative = translator.translate(leaRipRelativeBytes, guestRIP: 0x40020A)
        precondition(leaRipRelative.isComplete && leaRipRelative.instructionCount == 1)
        precondition(leaRipRelative.guestBytesConsumed == 7)
        precondition(word(leaRipRelative.machineCode, 0) == 0xD2806006)
        precondition(word(leaRipRelative.machineCode, 1) == 0xF2A00806)
        let leaRipAtAnotherAddress = translator.translate(leaRipRelativeBytes, guestRIP: 0x50020A)
        precondition(leaRipAtAnotherAddress.machineCode != leaRipRelative.machineCode)
        let leaRipWithoutAddress = translator.translate(leaRipRelativeBytes)
        precondition(leaRipWithoutAddress.stopReason == .unsupportedInstruction)
        precondition(leaRipWithoutAddress.guestBytesConsumed == 0)

        let leaLargeDisplacementBytes = Data([0x48, 0x8D, 0x94, 0x88, 0x00, 0x10, 0, 0])
        let leaLargeDisplacement = translator.translate(leaLargeDisplacementBytes)
        precondition(leaLargeDisplacement.isComplete && leaLargeDisplacement.guestBytesConsumed == 8)
        precondition(leaLargeDisplacement.instructionCount == 1)
        precondition(word(leaLargeDisplacement.machineCode, 0) == 0x8B010802)
        precondition(word(leaLargeDisplacement.machineCode, 1) == 0xD2820010) // MOVZ X16, #0x1000
        precondition(word(leaLargeDisplacement.machineCode, 2) == 0x8B100042) // ADD X2, X2, X16

        let leaLargeNegative = translator.translate(Data([0x48, 0x8D, 0x94, 0x88, 0x00, 0xF0, 0xFF, 0xFF]))
        precondition(leaLargeNegative.isComplete && leaLargeNegative.guestBytesConsumed == 8)
        precondition(leaLargeNegative.instructionCount == 1)
        precondition(word(leaLargeNegative.machineCode, 0) == 0x8B010802)
        precondition(word(leaLargeNegative.machineCode, 1) == 0xD29E0010) // MOVZ X16, #0xF000
        precondition(word(leaLargeNegative.machineCode, 2) == 0xF2BFFFF0)
        precondition(word(leaLargeNegative.machineCode, 3) == 0xF2DFFFF0)
        precondition(word(leaLargeNegative.machineCode, 4) == 0xF2FFFFF0)
        precondition(word(leaLargeNegative.machineCode, 5) == 0x8B100042)

        let leaLargeBaseOnly = translator.translate(Data([0x48, 0x8D, 0x90, 0x00, 0x10, 0, 0]))
        precondition(leaLargeBaseOnly.isComplete && leaLargeBaseOnly.guestBytesConsumed == 7)
        precondition(word(leaLargeBaseOnly.machineCode, 0) == 0xAA0003E2) // MOV X2, X0
        precondition(word(leaLargeBaseOnly.machineCode, 1) == 0xD2820010)
        precondition(word(leaLargeBaseOnly.machineCode, 2) == 0x8B100042)

        let lea32Large = translator.translate(Data([0x8D, 0x94, 0x88, 0x00, 0x10, 0, 0]))
        precondition(lea32Large.isComplete && lea32Large.guestBytesConsumed == 7)
        precondition(word(lea32Large.machineCode, 0) == 0x0B010802)
        precondition(word(lea32Large.machineCode, 1) == 0x52820010) // MOVZ W16, #0x1000
        precondition(word(lea32Large.machineCode, 2) == 0x0B100042) // ADD W2, W2, W16

        let leaLargeOutputLimited = translator.translate(leaLargeDisplacementBytes, maximumOutputBytes: 8)
        precondition(leaLargeOutputLimited.stopReason == .outputLimit)
        precondition(leaLargeOutputLimited.guestBytesConsumed == 0 && leaLargeOutputLimited.machineCode.isEmpty)

        let leaRegisterMode = translator.translate(Data([0x48, 0x8D, 0xD0]))
        precondition(leaRegisterMode.stopReason == .unsupportedInstruction)
        precondition(leaRegisterMode.guestBytesConsumed == 0 && leaRegisterMode.fallbackOpcode == 0x48)

        let leaTruncated = translator.translate(Data([0x48, 0x8D, 0x14, 0x25, 0x01]))
        precondition(leaTruncated.stopReason == .truncatedInstruction)
        precondition(leaTruncated.guestBytesConsumed == 0 && leaTruncated.fallbackOpcode == 0x48)

        let leaOutputLimited = translator.translate(lea64Code, maximumOutputBytes: 4)
        precondition(leaOutputLimited.stopReason == .outputLimit)
        precondition(leaOutputLimited.guestBytesConsumed == 0 && leaOutputLimited.machineCode.isEmpty)

        // CWDE/CDQE and CDQ/CQO preserve x86 flags and use the fixed accumulator registers.
        let cwde = translator.translate(Data([0x98]))
        precondition(cwde.isComplete && cwde.instructionCount == 1)
        precondition(word(cwde.machineCode, 0) == 0x13003C00) // SXTH W0, W0
        let cdqe = translator.translate(Data([0x48, 0x98]))
        precondition(cdqe.isComplete && cdqe.instructionCount == 1)
        precondition(word(cdqe.machineCode, 0) == 0x93407C00) // SXTW X0, W0
        let cdq = translator.translate(Data([0x99]))
        precondition(cdq.isComplete && cdq.instructionCount == 1)
        precondition(word(cdq.machineCode, 0) == 0x131F7C02) // ASR W2, W0, #31
        let cqo = translator.translate(Data([0x48, 0x99]))
        precondition(cqo.isComplete && cqo.instructionCount == 1)
        precondition(word(cqo.machineCode, 0) == 0x937FFC02) // ASR X2, X0, #63
        let signExtensionBlock = translator.translate(Data([0xB8, 0x00, 0x80, 0x00, 0x00, 0x98, 0x99]))
        precondition(signExtensionBlock.isComplete && signExtensionBlock.instructionCount == 3)
        // CBW/CWD preserve the upper 48 bits while updating only AX/DX.
        let cbw = translator.translate(Data([0x66, 0x98]))
        precondition(cbw.isComplete && cbw.guestBytesConsumed == 2 && cbw.instructionCount == 1)
        precondition(word(cbw.machineCode, 0) == 0x93401C10) // SBFM X16, X0, #0, #7
        precondition(word(cbw.machineCode, 1) == 0xB3403E00) // BFI X0, X16, #0, #16
        let cwd = translator.translate(Data([0x66, 0x99]))
        precondition(cwd.isComplete && cwd.guestBytesConsumed == 2 && cwd.instructionCount == 1)
        precondition(word(cwd.machineCode, 0) == 0x934F3C10) // SBFX X16, X0, #15, #1
        precondition(word(cwd.machineCode, 1) == 0xB3403E02) // BFI X2, X16, #0, #16
        let cdqeWithOperandOverride = translator.translate(Data([0x66, 0x48, 0x98]))
        precondition(cdqeWithOperandOverride.isComplete && cdqeWithOperandOverride.machineCode == cdqe.machineCode)
        let cqoWithOperandOverride = translator.translate(Data([0x66, 0x48, 0x99]))
        precondition(cqoWithOperandOverride.isComplete && cqoWithOperandOverride.machineCode == cqo.machineCode)

        // Register-only accumulator XCHG forms preserve 32/64-bit semantics.
        let exchanges = translator.translate(Data([0x91, 0x49, 0x90]))
        precondition(exchanges.isComplete && exchanges.instructionCount == 2)
        precondition(word(exchanges.machineCode, 0) == 0x4A010000)
        precondition(word(exchanges.machineCode, 1) == 0x4A010001)
        precondition(word(exchanges.machineCode, 2) == 0x4A010000)
        precondition(word(exchanges.machineCode, 3) == 0xCA080000)
        precondition(word(exchanges.machineCode, 4) == 0xCA080008)
        precondition(word(exchanges.machineCode, 5) == 0xCA080000)

        let exchange32High = translator.translate(Data([0x41, 0x90]))
        precondition(exchange32High.isComplete && exchange32High.instructionCount == 1)
        precondition(word(exchange32High.machineCode, 0) == 0x4A080000)
        precondition(word(exchange32High.machineCode, 1) == 0x4A080008)
        precondition(word(exchange32High.machineCode, 2) == 0x4A080000)
        // REX.X is ignored for register-only ModRM forms; REX.B still selects R8D.
        let exchange32HighWithIgnoredIndex = translator.translate(Data([0x43, 0x87, 0xC0]))
        precondition(exchange32HighWithIgnoredIndex.isComplete && exchange32HighWithIgnoredIndex.instructionCount == 1)
        precondition(exchange32HighWithIgnoredIndex.guestBytesConsumed == 3)
        precondition(exchange32HighWithIgnoredIndex.machineCode.count == 12)
        precondition(word(exchange32HighWithIgnoredIndex.machineCode, 0) == 0x4A000108)
        precondition(word(exchange32HighWithIgnoredIndex.machineCode, 1) == 0x4A000100)
        precondition(word(exchange32HighWithIgnoredIndex.machineCode, 2) == 0x4A000108)

        let extendedAccumulatorExchange = translator.translate(Data([0x4D, 0x97]))
        precondition(extendedAccumulatorExchange.isComplete && extendedAccumulatorExchange.instructionCount == 1)
        precondition(word(extendedAccumulatorExchange.machineCode, 0) == 0xCA0F0000)
        precondition(word(extendedAccumulatorExchange.machineCode, 1) == 0xCA0F000F)
        precondition(word(extendedAccumulatorExchange.machineCode, 2) == 0xCA0F0000)

        let nop = translator.translate(Data([0x90]))
        precondition(nop.isComplete && nop.instructionCount == 1)
        precondition(word(nop.machineCode, 0) == 0xD503201F)

        // PAUSE is a flag-neutral spin-wait hint and lowers to AArch64 NOP.
        let pause = translator.translate(Data([0xF3, 0x90]))
        precondition(pause.isComplete && pause.guestBytesConsumed == 2 && pause.instructionCount == 1)
        precondition(word(pause.machineCode, 0) == 0xD503201F)
        let pauseThenMove = translator.translate(Data([0xF3, 0x90, 0xB8, 0x2A, 0, 0, 0]))
        precondition(pauseThenMove.isComplete && pauseThenMove.guestBytesConsumed == 7)
        precondition(pauseThenMove.instructionCount == 2 && pauseThenMove.machineCode.count == 8)
        precondition(word(pauseThenMove.machineCode, 0) == 0xD503201F)
        precondition(word(pauseThenMove.machineCode, 1) == 0x52800540) // MOVZ W0, #42
        let pauseTruncated = translator.translate(Data([0xF3]))
        precondition(pauseTruncated.stopReason == .truncatedInstruction)
        precondition(pauseTruncated.guestBytesConsumed == 0)
        let otherF3 = translator.translate(Data([0xF3, 0x91]))
        precondition(otherF3.stopReason == .unsupportedInstruction)
        precondition(otherF3.guestBytesConsumed == 0 && otherF3.fallbackOpcode == 0xF3)

        let xchg64 = translator.translate(Data([0x48, 0x87, 0xD8]))
        precondition(xchg64.isComplete && xchg64.guestBytesConsumed == 3 && xchg64.instructionCount == 1)
        precondition(word(xchg64.machineCode, 0) == 0xCA030000)
        precondition(word(xchg64.machineCode, 1) == 0xCA030003)
        precondition(word(xchg64.machineCode, 2) == 0xCA030000)

        let xchg32 = translator.translate(Data([0x87, 0xD8]))
        precondition(xchg32.isComplete && xchg32.instructionCount == 1)
        precondition(word(xchg32.machineCode, 0) == 0x4A030000)
        precondition(word(xchg32.machineCode, 1) == 0x4A030003)
        precondition(word(xchg32.machineCode, 2) == 0x4A030000)

        let xchgExtended = translator.translate(Data([0x4D, 0x87, 0xC8]))
        precondition(xchgExtended.isComplete && xchgExtended.instructionCount == 1)
        precondition(word(xchgExtended.machineCode, 0) == 0xCA090108)
        precondition(word(xchgExtended.machineCode, 1) == 0xCA090109)
        precondition(word(xchgExtended.machineCode, 2) == 0xCA090108)

        let xchgSameRegister = translator.translate(Data([0x87, 0xC0]))
        precondition(xchgSameRegister.isComplete && xchgSameRegister.instructionCount == 1)
        precondition(word(xchgSameRegister.machineCode, 0) == 0x2A0003E0)

        // Register-only MOVZX/MOVSX byte and word sources to 32/64-bit destinations.
        let movzxByte = translator.translate(Data([0x0F, 0xB6, 0xC3]))
        precondition(movzxByte.isComplete && movzxByte.instructionCount == 1)
        precondition(word(movzxByte.machineCode, 0) == 0x53001C60)
        let movzxWord = translator.translate(Data([0x0F, 0xB7, 0xC3]))
        precondition(movzxWord.isComplete && word(movzxWord.machineCode, 0) == 0x53003C60)
        let movzxByte64 = translator.translate(Data([0x48, 0x0F, 0xB6, 0xC3]))
        precondition(movzxByte64.isComplete && word(movzxByte64.machineCode, 0) == 0xD3401C60)
        let movzxWord64 = translator.translate(Data([0x48, 0x0F, 0xB7, 0xC3]))
        precondition(movzxWord64.isComplete && word(movzxWord64.machineCode, 0) == 0xD3403C60)
        let movsxByte = translator.translate(Data([0x0F, 0xBE, 0xC3]))
        precondition(movsxByte.isComplete && word(movsxByte.machineCode, 0) == 0x13001C60)
        let movsxWord = translator.translate(Data([0x0F, 0xBF, 0xC3]))
        precondition(movsxWord.isComplete && word(movsxWord.machineCode, 0) == 0x13003C60)
        let movsxByte64 = translator.translate(Data([0x48, 0x0F, 0xBE, 0xC3]))
        precondition(movsxByte64.isComplete && word(movsxByte64.machineCode, 0) == 0x93401C60)
        let movsxWord64 = translator.translate(Data([0x48, 0x0F, 0xBF, 0xC3]))
        precondition(movsxWord64.isComplete && word(movsxWord64.machineCode, 0) == 0x93403C60)

        // Without REX, rm=4 is AH. Any REX prefix selects SPL instead.
        let movzxHighByte = translator.translate(Data([0x0F, 0xB6, 0xC4]))
        precondition(movzxHighByte.isComplete && word(movzxHighByte.machineCode, 0) == 0x53083C00)
        let movzxWordHighByte = translator.translate(Data([0x66, 0x0F, 0xB6, 0xC4]))
        precondition(movzxWordHighByte.isComplete && movzxWordHighByte.guestBytesConsumed == 4)
        precondition(word(movzxWordHighByte.machineCode, 0) == 0xD3483C10) // UBFM X16, X0, #8, #15
        precondition(word(movzxWordHighByte.machineCode, 1) == 0xB3403E00) // BFI X0, X16, #0, #16
        let movsxWordHighByte = translator.translate(Data([0x66, 0x0F, 0xBE, 0xC4]))
        precondition(movsxWordHighByte.isComplete && movsxWordHighByte.guestBytesConsumed == 4)
        precondition(word(movsxWordHighByte.machineCode, 0) == 0x93483C10) // SBFM X16, X0, #8, #15
        precondition(word(movsxWordHighByte.machineCode, 1) == 0xB3403E00)
        let movzxWordREXW = translator.translate(Data([0x66, 0x48, 0x0F, 0xB6, 0xC4]))
        precondition(movzxWordREXW.isComplete && word(movzxWordREXW.machineCode, 0) == 0xD3401C80)
        let movzxWordMemory = translator.translate(Data([0x66, 0x0F, 0xB6, 0x00]))
        precondition(movzxWordMemory.stopReason == .unsupportedInstruction)
        let movzxWordFromWord = translator.translate(Data([0x66, 0x0F, 0xB7, 0xC0]))
        precondition(movzxWordFromWord.stopReason == .unsupportedInstruction)
        let movsxHighByte = translator.translate(Data([0x0F, 0xBE, 0xC4]))
        precondition(movsxHighByte.isComplete && word(movsxHighByte.machineCode, 0) == 0x13083C00)
        let movzxREXByte = translator.translate(Data([0x40, 0x0F, 0xB6, 0xC4]))
        precondition(movzxREXByte.isComplete && word(movzxREXByte.machineCode, 0) == 0x53001C80)
        let movzxREXExtended = translator.translate(Data([0x4D, 0x0F, 0xB6, 0xC8]))
        precondition(movzxREXExtended.isComplete && word(movzxREXExtended.machineCode, 0) == 0xD3401D09)

        // MOVSXD r32,r/m32 is a 32-bit register move and clears the upper half.
        let movsxd32 = translator.translate(Data([0x63, 0xC3]))
        precondition(movsxd32.isComplete && movsxd32.guestBytesConsumed == 2)
        precondition(word(movsxd32.machineCode, 0) == 0x2A0303E0) // ORR W0, WZR, W3
        let movsxd32Extended = translator.translate(Data([0x45, 0x63, 0xC8]))
        precondition(movsxd32Extended.isComplete && word(movsxd32Extended.machineCode, 0) == 0x2A0803E9)

        // 66 63 is a 16-bit move; the destination's upper 48 bits are preserved.
        let movsxd16 = translator.translate(Data([0x66, 0x63, 0xC3]))
        precondition(movsxd16.isComplete && movsxd16.guestBytesConsumed == 3)
        precondition(word(movsxd16.machineCode, 0) == 0xB3403C60) // BFI X0, X3, #0, #16
        let movsxd16Extended = translator.translate(Data([0x66, 0x45, 0x63, 0xC8]))
        precondition(movsxd16Extended.isComplete && word(movsxd16Extended.machineCode, 0) == 0xB3403D09)

        // REX.W selects the 64-bit sign-extending form, even with a 66 prefix.
        let movsxd64 = translator.translate(Data([0x48, 0x63, 0xC3]))
        precondition(movsxd64.isComplete && word(movsxd64.machineCode, 0) == 0x93407C60)
        let movsxdExtended = translator.translate(Data([0x4D, 0x63, 0xC8]))
        precondition(movsxdExtended.isComplete && word(movsxdExtended.machineCode, 0) == 0x93407D09)
        let movsxd64WithIgnored66 = translator.translate(Data([0x66, 0x48, 0x63, 0xC3]))
        precondition(movsxd64WithIgnored66.isComplete && word(movsxd64WithIgnored66.machineCode, 0) == 0x93407C60)

        for bytes in [[UInt8]([0x63, 0x00]), [UInt8]([0x66, 0x63, 0x00]), [UInt8]([0x48, 0x63, 0x00])] {
            let movsxdMemory = translator.translate(Data(bytes))
            precondition(movsxdMemory.stopReason == .unsupportedInstruction && movsxdMemory.guestBytesConsumed == 0)
        }
        let movsxdTruncated = translator.translate(Data([0x63]))
        precondition(movsxdTruncated.stopReason == .truncatedInstruction && movsxdTruncated.guestBytesConsumed == 0)

        // BSWAP is flag-neutral and maps to REV W/X, including REX.B registers.
        let bswap32 = translator.translate(Data([0x0F, 0xC8]))
        precondition(bswap32.isComplete && bswap32.guestBytesConsumed == 2 && bswap32.instructionCount == 1)
        precondition(word(bswap32.machineCode, 0) == 0x5AC00800)
        let bswap64 = translator.translate(Data([0x48, 0x0F, 0xC8]))
        precondition(bswap64.isComplete && bswap64.guestBytesConsumed == 3 && bswap64.instructionCount == 1)
        precondition(word(bswap64.machineCode, 0) == 0xDAC00C00)
        let bswapR9 = translator.translate(Data([0x49, 0x0F, 0xC9]))
        precondition(bswapR9.isComplete && word(bswapR9.machineCode, 0) == 0xDAC00D29)
        let bswapR8D = translator.translate(Data([0x41, 0x0F, 0xC8]))
        precondition(bswapR8D.isComplete && word(bswapR8D.machineCode, 0) == 0x5AC00908)
        // The 66 prefix is ignored by BSWAP; REX.W alone selects 64-bit width.
        let bswap32WithIgnored66 = translator.translate(Data([0x66, 0x0F, 0xC8]))
        precondition(bswap32WithIgnored66.isComplete && bswap32WithIgnored66.guestBytesConsumed == 3)
        precondition(word(bswap32WithIgnored66.machineCode, 0) == 0x5AC00800)
        let bswap64WithIgnored66 = translator.translate(Data([0x66, 0x48, 0x0F, 0xC8]))
        precondition(bswap64WithIgnored66.isComplete && bswap64WithIgnored66.guestBytesConsumed == 4)
        precondition(word(bswap64WithIgnored66.machineCode, 0) == 0xDAC00C00)
        let bswapTruncated = translator.translate(Data([0x0F]))
        precondition(bswapTruncated.stopReason == .truncatedInstruction && bswapTruncated.guestBytesConsumed == 0)

        // Multi-byte NOP consumes ModRM, SIB and displacement bytes without
        // evaluating the memory operand or changing guest state.
        for bytes in [
            [UInt8]([0x0F, 0x1F, 0xC0]),
            [UInt8]([0x66, 0x0F, 0x1F, 0xC0]),
            [UInt8]([0x0F, 0x1F, 0x44, 0x00, 0x00]),
            [UInt8]([0x0F, 0x1F, 0x84, 0x00, 0x00, 0x00, 0x00, 0x00]),
            [UInt8]([0x0F, 0x1F, 0x05, 0x00, 0x00, 0x00, 0x00]),
            [UInt8]([0x48, 0x0F, 0x1F, 0x44, 0x24, 0x08])
        ] {
            let nop = translator.translate(Data(bytes))
            precondition(nop.isComplete && nop.guestBytesConsumed == bytes.count)
            precondition(nop.instructionCount == 1)
            precondition(nop.machineCode == Data([0x1F, 0x20, 0x03, 0xD5]))
        }
        let malformedMultiByteNop = translator.translate(Data([0x0F, 0x1F, 0xC8]))
        precondition(malformedMultiByteNop.stopReason == .unsupportedInstruction)
        precondition(malformedMultiByteNop.guestBytesConsumed == 0)
        let truncatedMultiByteNop = translator.translate(Data([0x0F, 0x1F, 0x84, 0x00, 0x01]))
        precondition(truncatedMultiByteNop.stopReason == .truncatedInstruction)
        precondition(truncatedMultiByteNop.guestBytesConsumed == 0)

        // MOVZX/SX can follow an eligible block-start MOV in one translated block.
        let movThenExtend = translator.translate(Data([0xB8, 1, 0, 0, 0, 0x0F, 0xB6, 0xC0, 0x0F, 0x0B]))
        precondition(movThenExtend.stopReason == .unsupportedInstruction)
        precondition(movThenExtend.guestBytesConsumed == 8 && movThenExtend.instructionCount == 2)
        precondition(word(movThenExtend.machineCode, 1) == 0x53001C00)

        let movzxMemory = translator.translate(Data([0x0F, 0xB6, 0x00]))
        precondition(movzxMemory.stopReason == .unsupportedInstruction && movzxMemory.guestBytesConsumed == 0)
        let movzxTruncated = translator.translate(Data([0x0F, 0xB6]))
        precondition(movzxTruncated.stopReason == .truncatedInstruction && movzxTruncated.guestBytesConsumed == 0)
        let movzxUnknown = translator.translate(Data([0x0F, 0x0B]))
        precondition(movzxUnknown.stopReason == .unsupportedInstruction && movzxUnknown.guestBytesConsumed == 0)

        // SSE2 vector moves remain interpreter side exits until the AOT backend
        // has a verified XMM-state emitter; never emit an incomplete native block.
        for bytes in [[UInt8]([0x0F, 0x10, 0xC1]), [UInt8]([0x0F, 0x11, 0xC1])] {
            let sse2MoveFallback = translator.translate(Data(bytes))
            precondition(sse2MoveFallback.stopReason == .unsupportedInstruction)
            precondition(sse2MoveFallback.guestBytesConsumed == 0)
            precondition(sse2MoveFallback.fallbackOpcode == 0x0F)
        }

        let xchgMemory = translator.translate(Data([0x48, 0x87, 0x08]))
        precondition(xchgMemory.stopReason == .unsupportedInstruction)
        precondition(xchgMemory.guestBytesConsumed == 0 && xchgMemory.fallbackOpcode == 0x48)

        let xchgTruncated = translator.translate(Data([0x48, 0x87]))
        precondition(xchgTruncated.stopReason == .truncatedInstruction)
        precondition(xchgTruncated.guestBytesConsumed == 0 && xchgTruncated.fallbackOpcode == 0x48)

        // The complete x86 instruction length, including REX prefixes and
        // immediate bytes, must not exceed the architectural 15-byte limit.
        let legal15ByteInstruction = Data(
            [UInt8](repeating: 0x48, count: 6) + [0xB8] + [UInt8](repeating: 0, count: 8)
        )
        let legal15 = translator.translate(legal15ByteInstruction)
        precondition(legal15.isComplete)
        precondition(legal15.guestBytesConsumed == 15)

        let overlong16ByteInstruction = Data(
            [UInt8](repeating: 0x48, count: 7) + [0xB8] + [UInt8](repeating: 0, count: 8)
        )
        let overlong = translator.translate(overlong16ByteInstruction)
        precondition(overlong.stopReason == .unsupportedInstruction)
        precondition(overlong.guestBytesConsumed == 0)
        precondition(overlong.fallbackOpcode == 0x48)
        precondition(overlong.machineCode.isEmpty)

        // Bound guest input before copying/decoding it.
        let inputLimited = translator.translate(Data([0x90, 0x90]), maximumGuestBytes: 1)
        precondition(inputLimited.stopReason == .inputLimit)
        precondition(inputLimited.guestBytesConsumed == 1)
        precondition(inputLimited.isValid(for: Data([0x90, 0x90])))

        // With CET absent from the guest CPUID profile, ENDBR64 is a NOP.
        let endbr = translator.translate(Data([0xF3, 0x0F, 0x1E, 0xFA]))
        precondition(endbr.stopReason == .endOfInput)
        precondition(endbr.machineCode == Data([0x1F, 0x20, 0x03, 0xD5]))
        precondition(endbr.guestBytesConsumed == 4)
        precondition(endbr.instructionCount == 1)
        precondition(endbr.fallbackOffset == nil)
        precondition(endbr.fallbackOpcode == nil)

        let malformedEndbr = translator.translate(Data([0xF3, 0x0F, 0x1E, 0xFB]))
        precondition(malformedEndbr.stopReason == .unsupportedInstruction)
        precondition(malformedEndbr.guestBytesConsumed == 0)
        precondition(malformedEndbr.fallbackOpcode == 0xF3)

        let truncatedEndbr = translator.translate(Data([0xF3, 0x0F, 0x1E]))
        precondition(truncatedEndbr.stopReason == .truncatedInstruction)
        precondition(truncatedEndbr.guestBytesConsumed == 0)
        precondition(truncatedEndbr.fallbackOpcode == 0xF3)

        let inputLimitedEndbr = translator.translate(
            Data([0xF3, 0x0F, 0x1E, 0xFA]), maximumGuestBytes: 3
        )
        precondition(inputLimitedEndbr.stopReason == .inputLimit)
        precondition(inputLimitedEndbr.guestBytesConsumed == 0)
        precondition(inputLimitedEndbr.fallbackOffset == 0)

        // Arithmetic and memory operands stop before the unsupported instruction.
        let unsupportedGuest = Data([0xB8, 1, 0, 0, 0, 0x01, 0xD8])
        let fallback = translator.translate(unsupportedGuest)
        precondition(fallback.stopReason == .unsupportedInstruction)
        precondition(fallback.guestBytesConsumed == 5)
        precondition(fallback.fallbackOffset == 5)
        precondition(fallback.fallbackOpcode == 0x01)
        precondition(fallback.isCacheable)
        precondition(fallback.isValid(for: unsupportedGuest))

        // A truncated immediate is not consumed or partially emitted.
        let truncated = translator.translate(Data([0xB8, 0x01, 0x02]))
        precondition(truncated.stopReason == .truncatedInstruction)
        precondition(truncated.guestBytesConsumed == 0)
        precondition(truncated.machineCode.isEmpty)

        // Budgets stop at an instruction boundary.
        let instructionLimited = translator.translate(Data([0x90, 0x90]), maximumInstructions: 1)
        precondition(instructionLimited.stopReason == .instructionLimit)
        precondition(instructionLimited.guestBytesConsumed == 1)
        let outputLimited = translator.translate(
            Data([0x48, 0xB8, 0xEF, 0xCD, 0xAB, 0x90, 0x78, 0x56, 0x34, 0x12]),
            maximumOutputBytes: 4
        )
        precondition(outputLimited.stopReason == .outputLimit)
        precondition(outputLimited.guestBytesConsumed == 0)

        // Multiple x86 instructions may form one block even though no single
        // instruction may exceed the architectural 15-byte limit.
        let multiInstructionBlock = translator.translate(Data([
            0xB8,1,0,0,0, 0xBB,2,0,0,0, 0xB9,3,0,0,0, 0xBA,4,0,0,0, 0x0F,0x0B
        ]))
        precondition(multiInstructionBlock.stopReason == .unsupportedInstruction)
        precondition(multiInstructionBlock.guestBytesConsumed == 20)
        precondition(multiInstructionBlock.instructionCount == 4)
        precondition(multiInstructionBlock.fallbackOpcode == 0x0F)
        precondition(X86_64AOTTranslator.translatorVersion == "29")
        let oversizedBudgets = translator.translate(
            guest, maximumInstructions: Int.max,
            maximumOutputBytes: Int.max & ~3,
            maximumGuestBytes: Int.max
        )
        precondition(oversizedBudgets.isComplete)
        precondition(oversizedBudgets.instructionCount == 3)


        // Register-only CMOVcc covers every x86 condition code. The first word
        // loads guest RFLAGS; branch words skip only the destination write.
        let cmovFirstBranchWords: [UInt32] = [
            0x36580050, 0x37580050, 0x36000050, 0x37000050,
            0x36300050, 0x37300050, 0x37000050, 0x37000070,
            0x36380050, 0x37380050, 0x36100050, 0x37100050,
            0x36380070, 0x36380070, 0x373000B0, 0x373000D0
        ]
        let cmovWordCounts = [4,4,4,4,4,4,5,5,4,4,4,4,7,7,8,8]
        for condition in 0..<16 {
            let cmov = translator.translate(Data([
                0x0F, UInt8(0x40 + condition), 0xC1, 0x0F, 0x0B
            ]))
            precondition(cmov.stopReason == .unsupportedInstruction)
            precondition(cmov.guestBytesConsumed == 3 && cmov.instructionCount == 1)
            precondition(cmov.fallbackOffset == 3 && cmov.fallbackOpcode == 0x0F)
            precondition(cmov.machineCode.count == cmovWordCounts[condition] * 4)
            precondition(word(cmov.machineCode, 0) == 0x2A0003E0) // MOV W0, W0: unconditional zero-extension
            precondition(word(cmov.machineCode, 1) == 0xF9400E30)
            precondition(word(cmov.machineCode, 2) == cmovFirstBranchWords[condition])
            precondition(word(cmov.machineCode, cmov.machineCode.count / 4 - 1) == 0x2A0103E0)
        }

        let cmov16 = translator.translate(Data([0x66,0x0F,0x45,0xC1,0x0F,0x0B]))
        precondition(cmov16.guestBytesConsumed == 4 && cmov16.instructionCount == 1)
        precondition(word(cmov16.machineCode, 2) == 0xB3403C20)
        let cmov64 = translator.translate(Data([0x48,0x0F,0x45,0xC1,0x0F,0x0B]))
        precondition(cmov64.guestBytesConsumed == 4 && cmov64.instructionCount == 1)
        precondition(word(cmov64.machineCode, 2) == 0xAA0103E0)
        let cmovExtended = translator.translate(Data([0x4D,0x0F,0x45,0xC1,0x0F,0x0B]))
        precondition(cmovExtended.guestBytesConsumed == 4 && cmovExtended.instructionCount == 1)
        precondition(word(cmovExtended.machineCode, 2) == 0xAA0903E8)
        let cmovREXWOverrides66 = translator.translate(Data([0x66,0x48,0x0F,0x45,0xC1,0x0F,0x0B]))
        precondition(cmovREXWOverrides66.guestBytesConsumed == 5)
        precondition(word(cmovREXWOverrides66.machineCode, 2) == 0xAA0103E0)

        let cmovMemorySource = translator.translate(Data([0x0F,0x45,0x01,0x0F,0x0B]))
        precondition(cmovMemorySource.stopReason == .unsupportedInstruction)
        precondition(cmovMemorySource.guestBytesConsumed == 0 && cmovMemorySource.instructionCount == 0)
        let cmovTruncated = translator.translate(Data([0x0F,0x45]))
        precondition(cmovTruncated.stopReason == .truncatedInstruction)
        precondition(cmovTruncated.guestBytesConsumed == 0)
        let cmovOverlong = translator.translate(Data(Array(repeating: UInt8(0x48), count: 13) + [0x0F,0x45,0xC1]))
        precondition(cmovOverlong.stopReason == .unsupportedInstruction)
        precondition(cmovOverlong.guestBytesConsumed == 0)

        print("Kenran Butō AOT decoder, AArch64 emission, CMOVcc conditions and interpreter fallback passed")
    }
}
