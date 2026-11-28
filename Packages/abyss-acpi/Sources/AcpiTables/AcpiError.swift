// SPDX-License-Identifier: BSD-2-Clause
// Port of AbyssBSD-Rust lib/acpi-tables/src/lib.rs (9a63d8e): `Error` and the `[u8; 4]`
// signatures (see Lib.swift for the differences from Rust that hold module-wide).

import Fmt

/// A four-byte table signature, e.g. `APIC`. Rust's `[u8; 4]`.
@frozen
public struct Signature: Equatable, Sendable, BitwiseCopyable {
    /// The bytes, first byte least significant.
    public var rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public init(_ a: UInt8, _ b: UInt8, _ c: UInt8, _ d: UInt8) {
        rawValue = UInt32(a) | UInt32(b) << 8 | UInt32(c) << 16 | UInt32(d) << 24
    }

    /// From four ASCII characters: `Signature("A", "P", "I", "C")`.
    public init(_ a: Unicode.Scalar, _ b: Unicode.Scalar, _ c: Unicode.Scalar, _ d: Unicode.Scalar) {
        self.init(
            UInt8(truncatingIfNeeded: a.value), UInt8(truncatingIfNeeded: b.value),
            UInt8(truncatingIfNeeded: c.value), UInt8(truncatingIfNeeded: d.value))
    }

    /// The first four bytes of `b`, which must hold at least four.
    init(_ b: Span<UInt8>) {
        self.init(b[0], b[1], b[2], b[3])
    }

    /// Byte `i` (0 to 3).
    public subscript(i: Int) -> UInt8 {
        precondition(i >= 0 && i < 4, "signature index out of range")
        return UInt8(truncatingIfNeeded: rawValue >> UInt32(i * 8))
    }

    /// `RSD ` as it appears in errors about the RSDP.
    public static let rsd = Signature("R", "S", "D", " ")
    /// `XSDT`.
    public static let xsdt = Signature("X", "S", "D", "T")
    /// `CSRT`.
    public static let csrt = Signature("C", "S", "R", "T")
    /// `DBG2`.
    public static let dbg2 = Signature("D", "B", "G", "2")
    /// `FACP`, the FADT.
    public static let facp = Signature("F", "A", "C", "P")
    /// `GTDT`.
    public static let gtdt = Signature("G", "T", "D", "T")
    /// `HPET`.
    public static let hpet = Signature("H", "P", "E", "T")
}

/// A `Malformed` reason: Rust's `&'static str`. Equality compares `id`. Only this module
/// makes them (the initialiser is internal), so one id is one message.
public struct Malformed: Equatable, Sendable {
    /// A number unique to the message, assigned here in order. Next free: 8.
    public let id: UInt16
    /// The message Rust carries.
    public let message: StaticString

    init(id: UInt16, _ message: StaticString) {
        self.id = id
        self.message = message
    }

    public static func == (a: Malformed, b: Malformed) -> Bool { a.id == b.id }

    public static let gasOutOfBounds = Malformed(id: 1, "GAS out of bounds")
    public static let gasAddress = Malformed(id: 2, "GAS address")
    public static let dbg2DeviceEntry = Malformed(id: 3, "DBG2 device entry")
    public static let csrtResourceGroup = Malformed(id: 4, "CSRT resource group")
    public static let csrtResourceDescriptor = Malformed(id: 5, "CSRT resource descriptor")
    public static let gtdtPlatformTimerTooShort = Malformed(id: 6, "GTDT platform timer too short")
    public static let gtdtPlatformTimerLength = Malformed(id: 7, "GTDT platform timer length")
}

/// Why a table was rejected.
public enum AcpiError: Error, Equatable, Sendable {
    /// The memory could not be read.
    case unreachable(UInt64)
    /// Wrong signature.
    case badSignature
    /// The checksum does not sum to zero.
    case badChecksum(Signature)
    /// A length field is too small or inconsistent.
    case badLength(Signature)
    /// The RSDP is ACPI 1.0 (no XSDT), which is not supported.
    case acpi1
    /// A field holds a value the parser cannot use.
    case malformed(Malformed)
}

// Rust's derived `Debug`: `Unreachable(4096)`, `BadChecksum([72, 80, 69, 84])`,
// `Malformed("GAS out of bounds")`. The messages are ASCII without quotes or escapes.

extension Signature: Reportable {
    public func report(to out: inout some TextOutput & ~Copyable) {
        out.write("[")
        out.write(self[0])
        out.write(", ")
        out.write(self[1])
        out.write(", ")
        out.write(self[2])
        out.write(", ")
        out.write(self[3])
        out.write("]")
    }
}

extension Malformed: Reportable {
    public func report(to out: inout some TextOutput & ~Copyable) {
        out.write("\"")
        out.write(message)
        out.write("\"")
    }
}

extension AcpiError: Reportable {
    public func report(to out: inout some TextOutput & ~Copyable) {
        switch self {
        case .unreachable(let pa):
            out.write("Unreachable(")
            out.write(pa)
            out.write(")")
        case .badSignature:
            out.write("BadSignature")
        case .badChecksum(let sig):
            out.write("BadChecksum(")
            out.write(sig)
            out.write(")")
        case .badLength(let sig):
            out.write("BadLength(")
            out.write(sig)
            out.write(")")
        case .acpi1:
            out.write("Acpi1")
        case .malformed(let why):
            out.write("Malformed(")
            out.write(why)
            out.write(")")
        }
    }
}
