// SPDX-License-Identifier: BSD-2-Clause
// New: integer formatting with the output of Rust's `format!` (docs/design/FMT.md §2.2).
//
// The rules, which Tests/FmtTests/Fixtures/int-formats.tsv checks against Rust itself:
// - zero fill (`{:05}`, `{:#010x}`) pads after the sign and the prefix, the width counts
//   both, and it ignores the alignment (`{:<05}` is `{:05}`), as Rust's `0` flag does;
// - space fill aligns right by default (`{:9}`, `{:>9}`), or left (`{:<6}`);
// - a non-decimal radix prints a negative value's two's complement at the type's width
//   (`{:x}` of an `i8` -42 is `d6`), and decimal prints `-` and the magnitude;
// - the prefix is always lowercase (`0x`, `0b`, `0o`); `uppercase` affects digits only.

/// How to write an integer: Rust's integer format specifiers as a value.
@frozen
public struct IntFormat: Sendable, Hashable {
    @frozen
    public enum Radix: UInt8, Sendable, Hashable { case binary = 2, octal = 8, decimal = 10, hex = 16 }
    @frozen
    public enum Fill: Sendable, Hashable { case space, zero }

    public var radix: Radix
    public var uppercase: Bool
    /// `0x`, `0o` or `0b` (Rust's `#`). Ignored for decimal.
    public var prefix: Bool
    /// The minimum total width, counting the sign and the prefix.
    public var width: Int
    public var fill: Fill
    /// For space fill only; zero fill always pads after the sign and prefix.
    public var align: Alignment

    @inlinable
    public init(radix: Radix = .decimal, uppercase: Bool = false, prefix: Bool = false, width: Int = 0,
                fill: Fill = .space, align: Alignment = .right) {
        self.radix = radix
        self.uppercase = uppercase
        self.prefix = prefix
        self.width = width
        self.fill = fill
        self.align = align
    }

    /// `{}`
    @inlinable public static var decimal: IntFormat { IntFormat() }
    /// `{:0N}`
    @inlinable public static func decimal(pad: Int) -> IntFormat { IntFormat(width: pad, fill: .zero) }
    /// `{:N}`, `{:>N}`, `{:<N}`
    @inlinable public static func decimal(width: Int, align: Alignment = .right) -> IntFormat {
        IntFormat(width: width, align: align)
    }
    /// `{:x}`
    @inlinable public static var hex: IntFormat { IntFormat(radix: .hex) }
    /// `{:0Nx}`
    @inlinable public static func hex(pad: Int) -> IntFormat { IntFormat(radix: .hex, width: pad, fill: .zero) }
    /// `{:Nx}`, `{:<Nx}` (space-padded)
    @inlinable public static func hex(width: Int, align: Alignment = .right) -> IntFormat {
        IntFormat(radix: .hex, width: width, align: align)
    }
    /// `{:X}`
    @inlinable public static var upperHex: IntFormat { IntFormat(radix: .hex, uppercase: true) }
    /// `{:0NX}`
    @inlinable public static func upperHex(pad: Int) -> IntFormat {
        IntFormat(radix: .hex, uppercase: true, width: pad, fill: .zero)
    }
    /// `{:#x}`
    @inlinable public static var prefixedHex: IntFormat { IntFormat(radix: .hex, prefix: true) }
    /// `{:#0Nx}` (N counts the `0x`)
    @inlinable public static func prefixedHex(pad: Int) -> IntFormat {
        IntFormat(radix: .hex, prefix: true, width: pad, fill: .zero)
    }
    /// `{:#X}`
    @inlinable public static var prefixedUpperHex: IntFormat { IntFormat(radix: .hex, uppercase: true, prefix: true) }
    /// `{:#0NX}`
    @inlinable public static func prefixedUpperHex(pad: Int) -> IntFormat {
        IntFormat(radix: .hex, uppercase: true, prefix: true, width: pad, fill: .zero)
    }
    /// `{:b}`, `{:0Nb}`
    @inlinable public static var binary: IntFormat { IntFormat(radix: .binary) }
    @inlinable public static func binary(pad: Int) -> IntFormat { IntFormat(radix: .binary, width: pad, fill: .zero) }
    /// `{:#b}`, `{:#0Nb}`
    @inlinable public static var prefixedBinary: IntFormat { IntFormat(radix: .binary, prefix: true) }
    @inlinable public static func prefixedBinary(pad: Int) -> IntFormat {
        IntFormat(radix: .binary, prefix: true, width: pad, fill: .zero)
    }
    /// `{:o}`, `{:0No}`
    @inlinable public static var octal: IntFormat { IntFormat(radix: .octal) }
    @inlinable public static func octal(pad: Int) -> IntFormat { IntFormat(radix: .octal, width: pad, fill: .zero) }
    /// `{:#o}`, `{:#0No}`
    @inlinable public static var prefixedOctal: IntFormat { IntFormat(radix: .octal, prefix: true) }
    @inlinable public static func prefixedOctal(pad: Int) -> IntFormat {
        IntFormat(radix: .octal, prefix: true, width: pad, fill: .zero)
    }
}

/// Writes `value` in `format` to `out` (TextOutput.write(_:_:) calls this).
@inlinable
public func writeInteger<T: FixedWidthInteger>(_ value: T, _ format: IntFormat,
                                               to out: inout some TextOutput & ~Copyable) {
    let decimal = format.radix == .decimal
    let negative = decimal && T.isSigned && value < 0
    // Decimal prints the magnitude; another radix prints the bits at the type's width.
    var m = decimal ? value.magnitude : T.Magnitude(truncatingIfNeeded: value)

    // Digits, least significant last, into the end of a buffer: 128 binary digits at most.
    var digits = InlineArray<128, UInt8>(repeating: 0)
    var start = 128
    let radix = T.Magnitude(format.radix.rawValue)
    let letter: UInt8 = format.uppercase ? 55 : 87  // 'A' - 10, 'a' - 10
    repeat {
        let (q, r) = m.quotientAndRemainder(dividingBy: radix)
        let d = UInt8(truncatingIfNeeded: r)
        start -= 1
        digits[start] = d < 10 ? 48 + d : letter + d
        m = q
    } while m != 0

    let prefix: UInt8? = switch (format.prefix, format.radix) {
    case (true, .hex): 120      // 'x'
    case (true, .octal): 111    // 'o'
    case (true, .binary): 98    // 'b'
    default: nil
    }
    let length = (128 - start) + (negative ? 1 : 0) + (prefix == nil ? 0 : 2)
    let pad = max(0, format.width - length)

    if format.fill == .space, format.align == .right { out.write(repeating: 32, count: pad) }
    if negative { out.write(byte: 45) }                            // '-'
    if let p = prefix { out.write(byte: 48); out.write(byte: p) }  // "0x", "0o", "0b"
    if format.fill == .zero { out.write(repeating: 48, count: pad) }
    out.write(utf8: digits.span.extracting(start..<128))
    if format.fill == .space, format.align == .left { out.write(repeating: 32, count: pad) }
}
