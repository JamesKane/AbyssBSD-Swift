// SPDX-License-Identifier: BSD-2-Clause
// Port of AbyssBSD-Rust lib/acpi-tables/src/hpet.rs (9a63d8e).
//
// IA-PC High Precision Event Timer table (IA-PC HPET Specification 1.0a
// §3.2.4).
//
// Behavior reference: `sys/dev/acpica/acpi_hpet.c`.
//
// Differences from Rust: `parse` is `Hpet(parsing:)`, and `hpet::BlockId` is
// `HpetBlockId` (the module namespace is gone); see Lib.swift for the rest.

private let blockIdOffset = headerLength
private let baseOffset = headerLength + 4
private let numberOffset = headerLength + 16
private let minTickOffset = headerLength + 17
private let pageProtectionOffset = headerLength + 19

/// A parsed HPET table.
public struct Hpet: Equatable, Sendable {
    /// The event timer block ID.
    public var blockId: HpetBlockId
    /// Where the timer block's registers are.
    public var base: Gas
    /// The HPET sequence number.
    public var number: UInt8
    /// The minimum periodic tick, in main counter ticks, that avoids lost
    /// interrupts.
    public var minTick: UInt16
    /// Page protection and OEM attributes.
    public var pageProtection: PageProtection

    public init(
        blockId: HpetBlockId, base: Gas, number: UInt8, minTick: UInt16,
        pageProtection: PageProtection
    ) {
        self.blockId = blockId
        self.base = base
        self.number = number
        self.minTick = minTick
        self.pageProtection = pageProtection
    }

    /// Parses an HPET table.
    ///
    /// - Throws: `.badSignature` for another table, `.badLength` if the fields
    ///   are missing.
    public init(parsing t: borrowing Sdt) throws(AcpiError) {
        if t.signature != .hpet {
            throw .badSignature
        }
        let f = Fields(t.bytes, .badLength(.hpet))
        blockId = HpetBlockId(rawValue: try f.u32(blockIdOffset))
        base = try f.gas(baseOffset)
        number = try f.u8(numberOffset)
        minTick = try f.u16(minTickOffset)
        pageProtection = PageProtection(rawValue: try f.u8(pageProtectionOffset))
    }
}

/// The event timer block ID, a copy of the timer's capabilities register
/// low half.
public struct HpetBlockId: Equatable, Sendable {
    public var rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    /// Hardware revision ID.
    public var hardwareRevision: UInt8 {
        UInt8(truncatingIfNeeded: rawValue)
    }

    /// The number of comparators in the first timer block.
    public var comparators: UInt8 {
        // At most 0x1f + 1, so it fits.
        UInt8(truncatingIfNeeded: (rawValue >> 8) & 0x1f) + 1
    }

    /// The main counter is 64 bits wide (`COUNT_SIZE_CAP`).
    public var counter64Bit: Bool {
        rawValue & (1 << 13) != 0
    }

    /// Legacy replacement interrupt routing is supported.
    public var legacyReplacement: Bool {
        rawValue & (1 << 15) != 0
    }

    /// The PCI vendor ID of the first timer block.
    public var vendorId: UInt16 {
        UInt16(truncatingIfNeeded: rawValue >> 16)
    }
}

/// Page protection: how much of the address space around the registers
/// is guaranteed free of other devices.
public struct PageProtection: Equatable, Sendable {
    public var rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    /// The protected region size in bytes, if stated (4 KiB or 64 KiB).
    public var protectedBytes: UInt32? {
        switch rawValue & 0xf {
        case 1: return 4096
        case 2: return 65_536
        default: return nil
        }
    }

    /// OEM attributes, bits 7:4.
    public var oemAttributes: UInt8 {
        rawValue >> 4
    }
}
