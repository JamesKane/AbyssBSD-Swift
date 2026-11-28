// SPDX-License-Identifier: BSD-2-Clause
// Port of AbyssBSD-Rust lib/acpi-tables/src/gas.rs (9a63d8e).
//
// The Generic Address Structure (ACPI 6.5 §5.2.3.2).
//
// Differences from Rust: `Gas::parse(b, off)` is `Gas(parsing:at:)`; `GAS_LEN` is
// `gasLength`. `AddressSpace` is `Reportable` (Rust's derived `Debug`). The bounds check cannot overflow (`off <= count - 12`).

import Fmt

/// Size of a GAS in a table.
public let gasLength = 12

/// Which address space a `Gas` points into.
public enum AddressSpace: Equatable, Sendable {
    /// System memory (MMIO).
    case memory
    /// x86 I/O ports.
    case io
    /// PCI configuration space.
    case pciConfig
    /// Anything else.
    case other(UInt8)
}

/// A register location.
public struct Gas: Equatable, Sendable {
    /// The address space.
    public var space: AddressSpace
    /// Register width in bits.
    public var bitWidth: UInt8
    /// Register offset in bits.
    public var bitOffset: UInt8
    /// Access size: 0 undefined, 1 byte, 2 word, 3 dword, 4 qword.
    public var accessSize: UInt8
    /// The address.
    public var address: UInt64

    public init(
        space: AddressSpace, bitWidth: UInt8, bitOffset: UInt8, accessSize: UInt8, address: UInt64
    ) {
        self.space = space
        self.bitWidth = bitWidth
        self.bitOffset = bitOffset
        self.accessSize = accessSize
        self.address = address
    }

    /// Parses the 12 bytes at `off`.
    ///
    /// - Throws: `.malformed` if the structure runs past `b`.
    public init(parsing b: Span<UInt8>, at off: Int) throws(AcpiError) {
        guard off >= 0, off <= b.count - gasLength else {
            throw .malformed(.gasOutOfBounds)
        }
        switch b[off] {
        case 0: space = .memory
        case 1: space = .io
        case 2: space = .pciConfig
        case let s: space = .other(s)
        }
        bitWidth = b[off + 1]
        bitOffset = b[off + 2]
        accessSize = b[off + 3]
        guard let address = u64At(b, off + 4) else { throw .malformed(.gasAddress) }
        self.address = address
    }

    /// Access width in bytes, from `accessSize` or else `bitWidth`.
    public var accessBytes: UInt8? {
        switch accessSize {
        case 1: return 1
        case 2: return 2
        case 3: return 4
        case 4: return 8
        default:
            switch bitWidth {
            case 8: return 1
            case 16: return 2
            case 32: return 4
            case 64: return 8
            default: return nil
            }
        }
    }
}

extension AddressSpace: Reportable {
    /// Rust's derived `Debug`: `Memory`, `Io`, `PciConfig`, `Other(7)`.
    public func report(to out: inout some TextOutput & ~Copyable) {
        switch self {
        case .memory: out.write("Memory")
        case .io: out.write("Io")
        case .pciConfig: out.write("PciConfig")
        case .other(let v):
            out.write("Other(")
            out.write(v)
            out.write(")")
        }
    }
}
