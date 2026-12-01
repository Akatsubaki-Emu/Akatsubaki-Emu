import Foundation

enum X86_64ALU {
    static let carry: UInt64 = 1 << 0
    static let parity: UInt64 = 1 << 2
    static let auxiliaryCarry: UInt64 = 1 << 4
    static let zero: UInt64 = 1 << 6
    static let sign: UInt64 = 1 << 7
    static let overflow: UInt64 = 1 << 11
    private static let arithmeticMask = carry | parity | auxiliaryCarry | zero | sign | overflow

    struct Result: Equatable {
        let value: UInt64
        let flags: UInt64
    }

    static func add(_ lhs: UInt64, _ rhs: UInt64, width64: Bool, flags: UInt64) -> Result {
        let mask = width64 ? UInt64.max : UInt64(UInt32.max)
        let signBit: UInt64 = width64 ? (UInt64(1) << 63) : (UInt64(1) << 31)
        let a = lhs & mask
        let b = rhs & mask
        let value = (a &+ b) & mask
        let carryOut = width64 ? (a > UInt64.max - b) : (a + b > UInt64(UInt32.max))
        let overflowOut = ((~(a ^ b) & (a ^ value)) & signBit) != 0
        let auxiliary = ((a ^ b ^ value) & 0x10) != 0
        return Result(value: value, flags: makeFlags(value, width64: width64, carry: carryOut,
            auxiliary: auxiliary, overflow: overflowOut, previous: flags))
    }

    static func add16(_ lhs: UInt16, _ rhs: UInt16, flags: UInt64) -> Result {
        let wide = UInt32(lhs) + UInt32(rhs)
        let value = UInt16(truncatingIfNeeded: wide)
        let carryOut = wide > 0xFFFF
        let overflowOut = ((~(lhs ^ rhs) & (lhs ^ value)) & 0x8000) != 0
        let auxiliary = ((lhs ^ rhs ^ value) & 0x10) != 0
        return Result(value: UInt64(value), flags: makeFlags16(value, carry: carryOut,
            auxiliary: auxiliary, overflow: overflowOut, previous: flags))
    }

    static func subtract(_ lhs: UInt64, _ rhs: UInt64, width64: Bool, flags: UInt64) -> Result {
        let mask = width64 ? UInt64.max : UInt64(UInt32.max)
        let signBit: UInt64 = width64 ? (UInt64(1) << 63) : (UInt64(1) << 31)
        let a = lhs & mask
        let b = rhs & mask
        let value = (a &- b) & mask
        let borrow = a < b
        let overflowOut = (((a ^ b) & (a ^ value)) & signBit) != 0
        let auxiliary = ((a ^ b ^ value) & 0x10) != 0
        return Result(value: value, flags: makeFlags(value, width64: width64, carry: borrow,
            auxiliary: auxiliary, overflow: overflowOut, previous: flags))
    }

    static func and(_ lhs: UInt64, _ rhs: UInt64, width64: Bool, flags: UInt64) -> Result {
        let mask = width64 ? UInt64.max : UInt64(UInt32.max)
        let value = (lhs & rhs) & mask
        return Result(value: value, flags: makeFlags(value, width64: width64, carry: false,
            auxiliary: false, overflow: false, previous: flags))
    }

    static func and16(_ lhs: UInt16, _ rhs: UInt16, flags: UInt64) -> Result {
        let value = lhs & rhs
        return Result(value: UInt64(value), flags: makeFlags16(value, carry: false,
            auxiliary: false, overflow: false, previous: flags))
    }

    static func subtract16(_ lhs: UInt16, _ rhs: UInt16, flags: UInt64) -> Result {
        let value = lhs &- rhs
        let borrow = lhs < rhs
        let overflowOut = (((lhs ^ rhs) & (lhs ^ value)) & 0x8000) != 0
        let auxiliary = ((lhs ^ rhs ^ value) & 0x10) != 0
        return Result(value: UInt64(value), flags: makeFlags16(value, carry: borrow,
            auxiliary: auxiliary, overflow: overflowOut, previous: flags))
    }

    static func addWithCarry(_ lhs: UInt64, _ rhs: UInt64, width64: Bool,
                              carryIn: Bool, flags: UInt64) -> Result {
        let mask = width64 ? UInt64.max : UInt64(UInt32.max)
        let signBit: UInt64 = width64 ? (UInt64(1) << 63) : (UInt64(1) << 31)
        let a = lhs & mask
        let b = rhs & mask
        let carryValue: UInt64 = carryIn ? 1 : 0
        let (partial, carryOut1) = a.addingReportingOverflow(b)
        let (sum, carryOut2) = partial.addingReportingOverflow(carryValue)
        let value = sum & mask
        let carryOut = width64 ? (carryOut1 || carryOut2) : (sum > UInt64(UInt32.max))
        let overflowOut = ((~(a ^ b) & (a ^ value)) & signBit) != 0
        let auxiliary = ((a ^ b ^ value) & 0x10) != 0
        return Result(value: value, flags: makeFlags(value, width64: width64, carry: carryOut,
            auxiliary: auxiliary, overflow: overflowOut, previous: flags))
    }

    static func addWithCarry16(_ lhs: UInt16, _ rhs: UInt16, carryIn: Bool,
                               flags: UInt64) -> Result {
        let wide = UInt32(lhs) + UInt32(rhs) + (carryIn ? 1 : 0)
        let value = UInt16(truncatingIfNeeded: wide)
        let carryOut = wide > 0xFFFF
        let overflowOut = ((~(lhs ^ rhs) & (lhs ^ value)) & 0x8000) != 0
        let auxiliary = ((lhs ^ rhs ^ value) & 0x10) != 0
        return Result(value: UInt64(value), flags: makeFlags16(value, carry: carryOut,
            auxiliary: auxiliary, overflow: overflowOut, previous: flags))
    }

    static func addWithCarry8(_ lhs: UInt8, _ rhs: UInt8, carryIn: Bool,
                              flags: UInt64) -> Result {
        let wide = UInt16(lhs) + UInt16(rhs) + (carryIn ? 1 : 0)
        let value = UInt8(truncatingIfNeeded: wide)
        let carryOut = wide > 0xFF
        let overflowOut = ((~(lhs ^ rhs) & (lhs ^ value)) & 0x80) != 0
        let auxiliary = ((lhs ^ rhs ^ value) & 0x10) != 0
        return Result(value: UInt64(value), flags: makeFlags8(value, carry: carryOut,
            auxiliary: auxiliary, overflow: overflowOut, previous: flags))
    }

    static func subtractWithBorrow(_ lhs: UInt64, _ rhs: UInt64, width64: Bool,
                                   borrowIn: Bool, flags: UInt64) -> Result {
        let mask = width64 ? UInt64.max : UInt64(UInt32.max)
        let signBit: UInt64 = width64 ? (UInt64(1) << 63) : (UInt64(1) << 31)
        let a = lhs & mask
        let b = rhs & mask
        let borrowValue: UInt64 = borrowIn ? 1 : 0
        let (partial, borrowOut1) = a.subtractingReportingOverflow(b)
        let (difference, borrowOut2) = partial.subtractingReportingOverflow(borrowValue)
        let value = difference & mask
        let borrowOut = width64 ? (borrowOut1 || borrowOut2) : (a < b || (borrowIn && a == b))
        let overflowOut = (((a ^ b) & (a ^ value)) & signBit) != 0
        let auxiliary = ((a ^ b ^ value) & 0x10) != 0
        return Result(value: value, flags: makeFlags(value, width64: width64, carry: borrowOut,
            auxiliary: auxiliary, overflow: overflowOut, previous: flags))
    }

    static func subtractWithBorrow16(_ lhs: UInt16, _ rhs: UInt16, borrowIn: Bool,
                                     flags: UInt64) -> Result {
        let value = lhs &- rhs &- (borrowIn ? 1 : 0)
        let borrowOut = lhs < rhs || (borrowIn && lhs == rhs)
        let overflowOut = (((lhs ^ rhs) & (lhs ^ value)) & 0x8000) != 0
        let auxiliary = ((lhs ^ rhs ^ value) & 0x10) != 0
        return Result(value: UInt64(value), flags: makeFlags16(value, carry: borrowOut,
            auxiliary: auxiliary, overflow: overflowOut, previous: flags))
    }

    static func subtractWithBorrow8(_ lhs: UInt8, _ rhs: UInt8, borrowIn: Bool,
                                    flags: UInt64) -> Result {
        let value = lhs &- rhs &- (borrowIn ? 1 : 0)
        let borrowOut = lhs < rhs || (borrowIn && lhs == rhs)
        let overflowOut = (((lhs ^ rhs) & (lhs ^ value)) & 0x80) != 0
        let auxiliary = ((lhs ^ rhs ^ value) & 0x10) != 0
        return Result(value: UInt64(value), flags: makeFlags8(value, carry: borrowOut,
            auxiliary: auxiliary, overflow: overflowOut, previous: flags))
    }

    static func or16(_ lhs: UInt16, _ rhs: UInt16, flags: UInt64) -> Result {
        let value = lhs | rhs
        return Result(value: UInt64(value), flags: makeFlags16(value, carry: false,
            auxiliary: false, overflow: false, previous: flags))
    }

    static func xor16(_ lhs: UInt16, _ rhs: UInt16, flags: UInt64) -> Result {
        let value = lhs ^ rhs
        return Result(value: UInt64(value), flags: makeFlags16(value, carry: false,
            auxiliary: false, overflow: false, previous: flags))
    }

    static func or(_ lhs: UInt64, _ rhs: UInt64, width64: Bool, flags: UInt64) -> Result {
        let mask = width64 ? UInt64.max : UInt64(UInt32.max)
        let value = (lhs | rhs) & mask
        return Result(value: value, flags: makeFlags(value, width64: width64, carry: false,
            auxiliary: false, overflow: false, previous: flags))
    }

    static func xor(_ lhs: UInt64, _ rhs: UInt64, width64: Bool, flags: UInt64) -> Result {
        let mask = width64 ? UInt64.max : UInt64(UInt32.max)
        let value = (lhs ^ rhs) & mask
        return Result(value: value, flags: makeFlags(value, width64: width64, carry: false,
            auxiliary: false, overflow: false, previous: flags))
    }

    static func add8(_ lhs: UInt8, _ rhs: UInt8, flags: UInt64) -> Result {
        let wide = UInt16(lhs) + UInt16(rhs)
        let value = UInt8(truncatingIfNeeded: wide)
        let carryOut = wide > 0xFF
        let overflowOut = ((~(lhs ^ rhs) & (lhs ^ value)) & 0x80) != 0
        let auxiliary = ((lhs ^ rhs ^ value) & 0x10) != 0
        return Result(value: UInt64(value), flags: makeFlags8(value, carry: carryOut,
            auxiliary: auxiliary, overflow: overflowOut, previous: flags))
    }

    static func subtract8(_ lhs: UInt8, _ rhs: UInt8, flags: UInt64) -> Result {
        let value = lhs &- rhs
        let borrow = lhs < rhs
        let overflowOut = (((lhs ^ rhs) & (lhs ^ value)) & 0x80) != 0
        let auxiliary = ((lhs ^ rhs ^ value) & 0x10) != 0
        return Result(value: UInt64(value), flags: makeFlags8(value, carry: borrow,
            auxiliary: auxiliary, overflow: overflowOut, previous: flags))
    }

    static func and8(_ lhs: UInt8, _ rhs: UInt8, flags: UInt64) -> Result {
        let value = lhs & rhs
        return Result(value: UInt64(value), flags: makeFlags8(value, carry: false,
            auxiliary: false, overflow: false, previous: flags))
    }

    static func or8(_ lhs: UInt8, _ rhs: UInt8, flags: UInt64) -> Result {
        let value = lhs | rhs
        return Result(value: UInt64(value), flags: makeFlags8(value, carry: false,
            auxiliary: false, overflow: false, previous: flags))
    }

    static func xor8(_ lhs: UInt8, _ rhs: UInt8, flags: UInt64) -> Result {
        let value = lhs ^ rhs
        return Result(value: UInt64(value), flags: makeFlags8(value, carry: false,
            auxiliary: false, overflow: false, previous: flags))
    }

    static func multiply(_ lhs: UInt64, _ rhs: UInt64, width64: Bool, flags: UInt64) -> Result {
        let value: UInt64
        let overflowOut: Bool
        if width64 {
            let product = Int64(bitPattern: lhs).multipliedFullWidth(by: Int64(bitPattern: rhs))
            value = product.low
            let expectedHigh: Int64 = value & (UInt64(1) << 63) == 0 ? 0 : -1
            overflowOut = product.high != expectedHigh
        } else {
            let left = Int64(Int32(bitPattern: UInt32(truncatingIfNeeded: lhs)))
            let right = Int64(Int32(bitPattern: UInt32(truncatingIfNeeded: rhs)))
            let product = left * right
            let low = UInt32(truncatingIfNeeded: product)
            value = UInt64(low)
            overflowOut = product != Int64(Int32(bitPattern: low))
        }
        var newFlags = flags & ~(carry | overflow)
        if overflowOut { newFlags |= carry | overflow }
        return Result(value: value, flags: newFlags)
    }

    static func multiply16(_ lhs: UInt64, _ rhs: UInt64, flags: UInt64) -> Result {
        let left = Int32(Int16(bitPattern: UInt16(truncatingIfNeeded: lhs)))
        let right = Int32(Int16(bitPattern: UInt16(truncatingIfNeeded: rhs)))
        let product = left * right
        let low = UInt16(truncatingIfNeeded: product)
        let overflowOut = product < Int32(Int16.min) || product > Int32(Int16.max)
        var newFlags = flags & ~(carry | overflow)
        if overflowOut { newFlags |= carry | overflow }
        return Result(value: UInt64(low), flags: newFlags)
    }

    enum ShiftKind {
        case left
        case logicalRight
        case arithmeticRight
    }

    enum DoubleShiftKind {
        case left
        case right
    }

    enum RotateKind {
        case left
        case right
    }

    enum CarryRotateKind {
        case left
        case right
    }

    private static func rotateBits(_ value: UInt64, count: UInt8, kind: RotateKind,
                                     bitCount: Int, countMask: UInt8, flags: UInt64) -> Result {
        let maskedCount = Int(count & countMask)
        guard maskedCount != 0 else { return Result(value: value, flags: flags) }
        let mask = bitCount == 64 ? UInt64.max : (UInt64(1) << bitCount) - 1
        let signBit = UInt64(1) << (bitCount - 1)
        let input = value & mask
        let rotation = maskedCount % bitCount
        let result: UInt64
        switch kind {
        case .left:
            result = rotation == 0
                ? input
                : ((input << rotation) | (input >> (bitCount - rotation))) & mask
        case .right:
            result = rotation == 0
                ? input
                : ((input >> rotation) | (input << (bitCount - rotation))) & mask
        }
        let carryOut: Bool
        switch kind {
        case .left: carryOut = result & 1 != 0
        case .right: carryOut = result & signBit != 0
        }
        var updatedFlags = flags & ~carry
        if carryOut { updatedFlags |= carry }
        if maskedCount == 1 {
            updatedFlags &= ~overflow
            let overflowOut: Bool
            switch kind {
            case .left: overflowOut = (result & signBit != 0) != carryOut
            case .right:
                overflowOut = (result & signBit != 0)
                    != (result & (signBit >> 1) != 0)
            }
            if overflowOut { updatedFlags |= overflow }
        }
        return Result(value: result, flags: updatedFlags)
    }

    static func rotate(_ value: UInt64, count: UInt8, kind: RotateKind,
                       width64: Bool, flags: UInt64) -> Result {
        rotateBits(value, count: count, kind: kind, bitCount: width64 ? 64 : 32,
                   countMask: width64 ? 0x3F : 0x1F, flags: flags)
    }

    static func rotate16(_ value: UInt16, count: UInt8, kind: RotateKind,
                         flags: UInt64) -> Result {
        rotateBits(UInt64(value), count: count, kind: kind, bitCount: 16,
                   countMask: 0x1F, flags: flags)
    }

    static func rotate8(_ value: UInt8, count: UInt8, kind: RotateKind,
                        flags: UInt64) -> Result {
        rotateBits(UInt64(value), count: count, kind: kind, bitCount: 8,
                   countMask: 0x1F, flags: flags)
    }

    private static func rotateThroughCarryBits(_ value: UInt64, count: UInt8,
                                                 kind: CarryRotateKind, bitCount: Int,
                                                 countMask: UInt8, flags: UInt64) -> Result {
        let maskedCount = Int(count & countMask)
        let effectiveCount = maskedCount % (bitCount + 1)
        guard effectiveCount != 0 else { return Result(value: value, flags: flags) }

        let mask = bitCount == 64 ? UInt64.max : (UInt64(1) << bitCount) - 1
        let signBit = UInt64(1) << (bitCount - 1)
        var rotated = value & mask
        var carryOut = flags & carry != 0
        for _ in 0..<effectiveCount {
            switch kind {
            case .left:
                let nextCarry = rotated & signBit != 0
                rotated = ((rotated << 1) & mask) | (carryOut ? 1 : 0)
                carryOut = nextCarry
            case .right:
                let nextCarry = rotated & 1 != 0
                rotated = (rotated >> 1) | (carryOut ? signBit : 0)
                carryOut = nextCarry
            }
        }

        var updatedFlags = flags & ~carry
        if carryOut { updatedFlags |= carry }
        if effectiveCount == 1 {
            updatedFlags &= ~overflow
            let overflowOut: Bool
            switch kind {
            case .left: overflowOut = (rotated & signBit != 0) != carryOut
            case .right:
                overflowOut = (rotated & signBit != 0)
                    != (rotated & (signBit >> 1) != 0)
            }
            if overflowOut { updatedFlags |= overflow }
        }
        return Result(value: rotated, flags: updatedFlags)
    }

    static func rotateThroughCarry(_ value: UInt64, count: UInt8, kind: CarryRotateKind,
                                   width64: Bool, flags: UInt64) -> Result {
        rotateThroughCarryBits(value, count: count, kind: kind,
                               bitCount: width64 ? 64 : 32,
                               countMask: width64 ? 0x3F : 0x1F, flags: flags)
    }

    static func rotateThroughCarry16(_ value: UInt16, count: UInt8, kind: CarryRotateKind,
                                     flags: UInt64) -> Result {
        rotateThroughCarryBits(UInt64(value), count: count, kind: kind,
                               bitCount: 16, countMask: 0x1F, flags: flags)
    }

    static func rotateThroughCarry8(_ value: UInt8, count: UInt8, kind: CarryRotateKind,
                                    flags: UInt64) -> Result {
        rotateThroughCarryBits(UInt64(value), count: count, kind: kind,
                               bitCount: 8, countMask: 0x1F, flags: flags)
    }

    static func shift(_ value: UInt64, count: UInt8, kind: ShiftKind,
                      width64: Bool, flags: UInt64) -> Result {
        let bitCount = width64 ? 64 : 32
        let mask = width64 ? UInt64.max : UInt64(UInt32.max)
        let signBit = UInt64(1) << (bitCount - 1)
        let masked = value & mask
        let countMask: UInt8 = width64 ? 0x3F : 0x1F
        let amount = Int(count & countMask)
        guard amount != 0 else { return Result(value: masked, flags: flags) }

        let result: UInt64
        let carryOut: Bool
        switch kind {
        case .left:
            carryOut = ((masked >> (bitCount - amount)) & 1) != 0
            result = (masked << amount) & mask
        case .logicalRight:
            carryOut = ((masked >> (amount - 1)) & 1) != 0
            result = masked >> amount
        case .arithmeticRight:
            carryOut = ((masked >> (amount - 1)) & 1) != 0
            if width64 {
                result = UInt64(bitPattern: Int64(bitPattern: masked) >> amount)
            } else {
                let signed = Int32(bitPattern: UInt32(truncatingIfNeeded: masked))
                result = UInt64(UInt32(bitPattern: signed >> amount))
            }
        }

        var updatedFlags = flags & ~(carry | parity | zero | sign)
        if amount == 1 { updatedFlags &= ~overflow }
        if carryOut { updatedFlags |= carry }
        if UInt8(truncatingIfNeeded: result).nonzeroBitCount.isMultiple(of: 2) {
            updatedFlags |= parity
        }
        if result & mask == 0 { updatedFlags |= zero }
        if result & signBit != 0 { updatedFlags |= sign }

        if amount == 1 {
            let overflowOut: Bool
            switch kind {
            case .left: overflowOut = (result & signBit != 0) != carryOut
            case .logicalRight: overflowOut = masked & signBit != 0
            case .arithmeticRight: overflowOut = false
            }
            if overflowOut { updatedFlags |= overflow }
        }
        return Result(value: result, flags: updatedFlags)
    }


    static func shift8(_ value: UInt8, count: UInt8, kind: ShiftKind, flags: UInt64) -> Result {
        let amount = Int(count & 0x1F)
        guard amount != 0 else { return Result(value: UInt64(value), flags: flags) }

        let result: UInt8
        let carryOut: Bool?
        switch kind {
        case .left:
            if amount < 8 {
                carryOut = ((value >> (8 - amount)) & 1) != 0
                result = value << amount
            } else {
                carryOut = amount == 8 ? (value & 1 != 0) : nil
                result = 0
            }
        case .logicalRight:
            if amount < 8 {
                carryOut = ((value >> (amount - 1)) & 1) != 0
                result = value >> amount
            } else {
                carryOut = amount == 8 ? (value & 0x80 != 0) : nil
                result = 0
            }
        case .arithmeticRight:
            if amount < 8 {
                carryOut = ((value >> (amount - 1)) & 1) != 0
                result = UInt8(bitPattern: Int8(bitPattern: value) >> amount)
            } else {
                let signSet = value & 0x80 != 0
                carryOut = amount == 8 ? signSet : nil
                result = signSet ? 0xFF : 0
            }
        }

        let carryFlag = carryOut ?? (flags & carry != 0)
        let overflowFlag: Bool
        if amount == 1 {
            switch kind {
            case .left: overflowFlag = (result & 0x80 != 0) != (carryOut ?? false)
            case .logicalRight: overflowFlag = value & 0x80 != 0
            case .arithmeticRight: overflowFlag = false
            }
        } else {
            overflowFlag = flags & overflow != 0
        }
        let updatedFlags = makeFlags8(
            result, carry: carryFlag,
            auxiliary: flags & auxiliaryCarry != 0,
            overflow: overflowFlag, previous: flags
        )
        return Result(value: UInt64(result), flags: updatedFlags)
    }

    static func shift16(_ value: UInt16, count: UInt8, kind: ShiftKind, flags: UInt64) -> Result {
        let masked = value
        let amount = Int(count & 0x1F)
        guard amount != 0 else { return Result(value: UInt64(masked), flags: flags) }

        let result: UInt16
        let carryOut: Bool?
        switch kind {
        case .left:
            if amount < 16 {
                carryOut = ((masked >> (16 - amount)) & 1) != 0
                result = masked << amount
            } else {
                carryOut = amount == 16 ? (masked & 1 != 0) : nil
                result = 0
            }
        case .logicalRight:
            if amount < 16 {
                carryOut = ((masked >> (amount - 1)) & 1) != 0
                result = masked >> amount
            } else {
                carryOut = amount == 16 ? (masked & 0x8000 != 0) : nil
                result = 0
            }
        case .arithmeticRight:
            if amount < 16 {
                carryOut = ((masked >> (amount - 1)) & 1) != 0
                result = UInt16(bitPattern: Int16(bitPattern: masked) >> amount)
            } else {
                let signSet = masked & 0x8000 != 0
                carryOut = amount == 16 ? signSet : nil
                result = signSet ? 0xFFFF : 0
            }
        }

        var updatedFlags = flags & ~(parity | zero | sign)
        if let carryOut {
            updatedFlags &= ~carry
            if carryOut { updatedFlags |= carry }
        }
        if amount == 1 { updatedFlags &= ~overflow }
        if UInt8(truncatingIfNeeded: result).nonzeroBitCount.isMultiple(of: 2) {
            updatedFlags |= parity
        }
        if result == 0 { updatedFlags |= zero }
        if result & 0x8000 != 0 { updatedFlags |= sign }

        if amount == 1 {
            let overflowOut: Bool
            switch kind {
            case .left: overflowOut = (result & 0x8000 != 0) != (carryOut ?? false)
            case .logicalRight: overflowOut = masked & 0x8000 != 0
            case .arithmeticRight: overflowOut = false
            }
            if overflowOut { updatedFlags |= overflow }
        }
        return Result(value: UInt64(result), flags: updatedFlags)
    }

    static func condition(_ code: UInt8, flags: UInt64) -> Bool {
        switch code & 0x0F {
        case 0x0: return flags & overflow != 0
        case 0x1: return flags & overflow == 0
        case 0x2: return flags & carry != 0
        case 0x3: return flags & carry == 0
        case 0x4: return flags & zero != 0
        case 0x5: return flags & zero == 0
        case 0x6: return flags & (carry | zero) != 0
        case 0x7: return flags & (carry | zero) == 0
        case 0x8: return flags & sign != 0
        case 0x9: return flags & sign == 0
        case 0xA: return flags & parity != 0
        case 0xB: return flags & parity == 0
        case 0xC: return (flags & sign != 0) != (flags & overflow != 0)
        case 0xD: return (flags & sign != 0) == (flags & overflow != 0)
        case 0xE: return flags & zero != 0 || (flags & sign != 0) != (flags & overflow != 0)
        case 0xF: return flags & zero == 0 && (flags & sign != 0) == (flags & overflow != 0)
        default: return false
        }
    }

    private static func makeFlags8(_ value: UInt8, carry: Bool,
                                    auxiliary: Bool, overflow: Bool, previous: UInt64) -> UInt64 {
        var result = (previous & ~arithmeticMask) | 0x2
        if carry { result |= self.carry }
        if value.nonzeroBitCount.isMultiple(of: 2) { result |= parity }
        if auxiliary { result |= auxiliaryCarry }
        if value == 0 { result |= zero }
        if value & 0x80 != 0 { result |= sign }
        if overflow { result |= self.overflow }
        return result
    }

    static func doubleShift(_ destination: UInt64, source: UInt64, count: UInt8,
                            width: Int, kind: DoubleShiftKind, flags: UInt64) -> Result {
        precondition(width == 16 || width == 32 || width == 64)
        let countMask: UInt8 = width == 64 ? 0x3F : 0x1F
        let amount = Int(count & countMask)
        let mask = width == 64 ? UInt64.max : (UInt64(1) << width) - 1
        let dest = destination & mask
        let src = source & mask
        guard amount != 0 else { return Result(value: dest, flags: flags) }

        let result: UInt64
        let carryOut: Bool?
        if width < 64 {
            switch kind {
            case .left:
                let combined = (dest << width) | src
                result = ((combined << amount) >> width) & mask
                carryOut = amount <= width
                    ? ((dest >> (width - amount)) & 1) != 0
                    : nil
            case .right:
                let combined = (src << width) | dest
                result = (combined >> amount) & mask
                carryOut = amount <= width
                    ? ((dest >> (amount - 1)) & 1) != 0
                    : nil
            }
        } else {
            switch kind {
            case .left:
                result = ((dest << amount) | (src >> (64 - amount))) & mask
                carryOut = ((dest >> (64 - amount)) & 1) != 0
            case .right:
                result = ((dest >> amount) | (src << (64 - amount))) & mask
                carryOut = ((dest >> (amount - 1)) & 1) != 0
            }
        }

        let signBit = UInt64(1) << (width - 1)
        var updatedFlags = flags & ~(parity | zero | sign)
        if let carryOut {
            updatedFlags &= ~carry
            if carryOut { updatedFlags |= carry }
        }
        if amount == 1 { updatedFlags &= ~overflow }
        if UInt8(truncatingIfNeeded: result).nonzeroBitCount.isMultiple(of: 2) {
            updatedFlags |= parity
        }
        if result == 0 { updatedFlags |= zero }
        if result & signBit != 0 { updatedFlags |= sign }

        if amount == 1 {
            let overflowOut: Bool
            switch kind {
            case .left:
                overflowOut = (result & signBit != 0) != (carryOut ?? false)
            case .right:
                overflowOut = (dest & signBit != 0) != (result & signBit != 0)
            }
            if overflowOut { updatedFlags |= overflow }
        }
        return Result(value: result, flags: updatedFlags)
    }

    private static func makeFlags16(_ value: UInt16, carry: Bool,
                                    auxiliary: Bool, overflow: Bool, previous: UInt64) -> UInt64 {
        var result = (previous & ~arithmeticMask) | 0x2
        if carry { result |= self.carry }
        if UInt8(truncatingIfNeeded: value).nonzeroBitCount.isMultiple(of: 2) { result |= parity }
        if auxiliary { result |= auxiliaryCarry }
        if value == 0 { result |= zero }
        if value & 0x8000 != 0 { result |= sign }
        if overflow { result |= self.overflow }
        return result
    }

    private static func makeFlags(_ value: UInt64, width64: Bool, carry: Bool,
                                  auxiliary: Bool, overflow: Bool, previous: UInt64) -> UInt64 {
        let mask = width64 ? UInt64.max : UInt64(UInt32.max)
        let signBit: UInt64 = width64 ? (UInt64(1) << 63) : (UInt64(1) << 31)
        var result = (previous & ~arithmeticMask) | 0x2
        if carry { result |= self.carry }
        if UInt8(truncatingIfNeeded: value).nonzeroBitCount.isMultiple(of: 2) { result |= parity }
        if auxiliary { result |= auxiliaryCarry }
        if value & mask == 0 { result |= zero }
        if value & signBit != 0 { result |= sign }
        if overflow { result |= self.overflow }
        return result
    }
}
