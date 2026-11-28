// SPDX-License-Identifier: BSD-2-Clause
// Port of AbyssBSD-Rust lib/guid/src/lib.rs (9a63d8e).
//
// GUIDs in the UEFI / GPT on-disk encoding.
//
// UEFI stores the first three fields little-endian and the last two as raw
// bytes, which differs from the big-endian order of the textual form. This
// type keeps the fields separate so the encoding is explicit.
//
// Differences from Rust:
// - `data4` (eight raw bytes) is held as a `UInt64` holding them big-endian, so
//   equality, hashing and the lexicographic ordering are the integer ones and
//   agree with Rust's derived `[u8; 8]` ones. `init(data1:data2:data3:data4:)`
//   still takes the eight bytes.
// - `[u8; 16]` and `[u8; 8]` are `InlineArray`s. `&str` is a `Span<UInt8>` of UTF-8
//   (`parse`, `mustParse`); host builds add `String` overloads. There is no
//   `StaticString` overload: reading one needs `unsafe`, and this module's ceiling
//   is zero (Rust `forbid(unsafe_code)`).
// - `const fn` has no Swift form: `parse` and `mustParse` run at run time, so a
//   malformed literal traps (`preconditionFailure`, Rust's `panic!`) when it is
//   first built, not at compile time.
// - `Display` is `Reportable` (`report(to:)`); the hand-written `Debug` is
//   `DebugReportable`. Rust's `NIL` is `Guid.nil`.
// - `ParseError` has the same cases; its derived `Debug` is a hand-written report.
// - Rust's `from_fields`, `from_be_bytes`, `from_uefi_bytes`, `to_uefi_bytes` and
//   `v8_from_bytes` are `init(data1:data2:data3:data4:)`, `init(beBytes:)`,
//   `init(uefiBytes:)`, `uefiBytes` and `v8(fromBytes:)`.

import Fmt

/// A 128-bit globally unique identifier.
public struct Guid: Sendable, Hashable, Comparable, BitwiseCopyable {
    private var data1: UInt32
    private var data2: UInt16
    private var data3: UInt16
    /// The eight raw bytes, first byte most significant.
    private var data4: UInt64

    /// Why a textual GUID was rejected.
    public enum ParseError: Error, Sendable, Equatable {
        /// The string is not 36 characters long.
        case length
        /// A hyphen is missing from one of the four group separators.
        case separator
        /// A character other than a hex digit appears in a group.
        case digit
    }

    private init(_ data1: UInt32, _ data2: UInt16, _ data3: UInt16, packed data4: UInt64) {
        self.data1 = data1
        self.data2 = data2
        self.data3 = data3
        self.data4 = data4
    }

    private static func pack(_ b: InlineArray<16, UInt8>, from i: Int) -> UInt64 {
        var v: UInt64 = 0
        var k = 0
        while k < 8 {
            v = v << 8 | UInt64(b[i + k])
            k += 1
        }
        return v
    }

    /// The all-zero GUID, which GPT uses to mark an unused partition entry.
    public static let `nil` = Guid(0, 0, 0, packed: 0)

    /// Builds a GUID from its four fields.
    public init(data1: UInt32, data2: UInt16, data3: UInt16, data4: InlineArray<8, UInt8>) {
        var v: UInt64 = 0
        var k = 0
        while k < 8 {
            v = v << 8 | UInt64(data4[k])
            k += 1
        }
        self.init(data1, data2, data3, packed: v)
    }

    /// Parses the canonical `xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx` form.
    public static func parse(_ s: Span<UInt8>) throws(ParseError) -> Guid {
        if s.count != 36 {
            throw .length
        }
        if s[8] != 0x2D || s[13] != 0x2D || s[18] != 0x2D || s[23] != 0x2D {
            throw .separator
        }
        var raw = InlineArray<16, UInt8>(repeating: 0)
        var out = 0
        var i = 0
        while i < 36 {
            if i == 8 || i == 13 || i == 18 || i == 23 {
                i += 1
                continue
            }
            guard let hi = hex(s[i]) else { throw .digit }
            guard let lo = hex(s[i + 1]) else { throw .digit }
            raw[out] = (hi << 4) | lo
            out += 1
            i += 2
        }
        return Guid(beBytes: raw)
    }

    /// Like ``parse(_:)``, but traps on a malformed literal.
    public static func mustParse(_ s: Span<UInt8>) -> Guid {
        do throws(ParseError) {
            return try parse(s)
        } catch {
            preconditionFailure("malformed GUID literal")
        }
    }

    /// Interprets 16 bytes in textual (big-endian, RFC 9562) order.
    public init(beBytes b: InlineArray<16, UInt8>) {
        self.init(
            UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3]),
            UInt16(b[4]) << 8 | UInt16(b[5]),
            UInt16(b[6]) << 8 | UInt16(b[7]),
            packed: Guid.pack(b, from: 8))
    }

    /// Decodes the UEFI / GPT on-disk (mixed-endian) encoding.
    public init(uefiBytes b: InlineArray<16, UInt8>) {
        self.init(
            UInt32(b[3]) << 24 | UInt32(b[2]) << 16 | UInt32(b[1]) << 8 | UInt32(b[0]),
            UInt16(b[5]) << 8 | UInt16(b[4]),
            UInt16(b[7]) << 8 | UInt16(b[6]),
            packed: Guid.pack(b, from: 8))
    }

    /// Encodes in the UEFI / GPT on-disk (mixed-endian) encoding.
    public var uefiBytes: InlineArray<16, UInt8> {
        var out = InlineArray<16, UInt8>(repeating: 0)
        out[0] = UInt8(truncatingIfNeeded: data1)
        out[1] = UInt8(truncatingIfNeeded: data1 >> 8)
        out[2] = UInt8(truncatingIfNeeded: data1 >> 16)
        out[3] = UInt8(truncatingIfNeeded: data1 >> 24)
        out[4] = UInt8(truncatingIfNeeded: data2)
        out[5] = UInt8(truncatingIfNeeded: data2 >> 8)
        out[6] = UInt8(truncatingIfNeeded: data3)
        out[7] = UInt8(truncatingIfNeeded: data3 >> 8)
        var k = 0
        while k < 8 {
            out[8 + k] = UInt8(truncatingIfNeeded: data4 >> UInt64(56 - 8 * k))
            k += 1
        }
        return out
    }

    /// Makes an RFC 9562 version 8 (vendor-defined) GUID from 16 bytes of
    /// caller-chosen data, such as a hash of a stable name. Used for
    /// reproducible disk images.
    public static func v8(fromBytes b: InlineArray<16, UInt8>) -> Guid {
        var b = b
        b[6] = (b[6] & 0x0f) | 0x80
        b[8] = (b[8] & 0x3f) | 0x80
        return Guid(beBytes: b)
    }

    // Rust's derived `Ord`: the fields in order, `data4` bytewise.
    public static func < (a: Guid, b: Guid) -> Bool {
        if a.data1 != b.data1 { return a.data1 < b.data1 }
        if a.data2 != b.data2 { return a.data2 < b.data2 }
        if a.data3 != b.data3 { return a.data3 < b.data3 }
        return a.data4 < b.data4
    }
}

private func hex(_ c: UInt8) -> UInt8? {
    switch c {
    case 0x30...0x39: return c - 0x30
    case 0x61...0x66: return c - 0x61 + 10
    case 0x41...0x46: return c - 0x41 + 10
    default: return nil
    }
}

extension Guid: Reportable {
    public func report(to out: inout some TextOutput & ~Copyable) {
        out.write(data1, .upperHex(pad: 8))
        out.write("-")
        out.write(data2, .upperHex(pad: 4))
        out.write("-")
        out.write(data3, .upperHex(pad: 4))
        out.write("-")
        out.write(UInt16(truncatingIfNeeded: data4 >> 48), .upperHex(pad: 4))
        out.write("-")
        out.write(data4 & 0xffff_ffff_ffff, .upperHex(pad: 12))
    }
}

extension Guid: DebugReportable {
    public func debugReport(to out: inout some TextOutput & ~Copyable) {
        out.write("Guid(")
        report(to: &out)
        out.write(")")
    }
}

extension Guid.ParseError: DebugReportable {
    public func debugReport(to out: inout some TextOutput & ~Copyable) {
        switch self {
        case .length: out.write("Length")
        case .separator: out.write("Separator")
        case .digit: out.write("Digit")
        }
    }
}

#if !hasFeature(Embedded)
extension Guid {
    /// Parses a `String` (host convenience for ``parse(_:)``).
    public static func parse(_ s: String) throws(ParseError) -> Guid {
        let bytes = Array(s.utf8)
        return try parse(bytes.span)
    }

    /// Traps on a malformed `String` (host convenience for ``mustParse(_:)``).
    public static func mustParse(_ s: String) -> Guid {
        let bytes = Array(s.utf8)
        return mustParse(bytes.span)
    }
}
#endif
