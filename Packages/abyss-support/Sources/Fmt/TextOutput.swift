// SPDX-License-Identifier: BSD-2-Clause
// New: the replacement for core::fmt in Embedded code (docs/design/FMT.md, PORTING_SPEC §6).
//
// A sink for text. Conformers implement `write(utf8:)`; everything else is built on it
// without allocating. Generic helpers are `@inlinable` so Embedded Swift specialises them
// in the client module. `mutating`, because a buffer sink advances as it is written.

/// A sink for UTF-8 text: the console, a log ring, a fixed buffer, a growable byte array.
public protocol TextOutput: ~Copyable {
    mutating func write(utf8: Span<UInt8>)
}

/// Where padding goes. Rust pads text on the right (`Alignment.left`) and numbers on the
/// left (`.right`) unless a specifier says otherwise.
@frozen
public enum Alignment: Sendable, Hashable { case left, right }

extension TextOutput where Self: ~Copyable {
    /// Writes a string literal.
    @inlinable
    public mutating func write(_ text: StaticString) {
        text.withUTF8Buffer { buffer in
            // SAFETY: a StaticString's UTF-8 storage is immortal and holds `buffer.count` bytes,
            // and the span does not outlive this closure.
            write(utf8: unsafe buffer.span)
        }
    }

    /// Writes one byte (an ASCII character, or one byte of an encoded scalar).
    @inlinable
    public mutating func write(byte: UInt8) {
        let one = InlineArray<1, UInt8>(repeating: byte)
        write(utf8: one.span)
    }

    /// Writes one Unicode scalar, UTF-8 encoded: Rust's `{}` of a `char`.
    @inlinable
    public mutating func write(scalar: Unicode.Scalar) {
        let v = scalar.value
        var b = InlineArray<4, UInt8>(repeating: 0)
        let n: Int
        if v < 0x80 { b[0] = UInt8(v); n = 1 }
        else if v < 0x800 { b[0] = 0xC0 | UInt8(v >> 6); b[1] = 0x80 | UInt8(v & 0x3F); n = 2 }
        else if v < 0x1_0000 {
            b[0] = 0xE0 | UInt8(v >> 12); b[1] = 0x80 | UInt8((v >> 6) & 0x3F); b[2] = 0x80 | UInt8(v & 0x3F); n = 3
        } else {
            b[0] = 0xF0 | UInt8(v >> 18); b[1] = 0x80 | UInt8((v >> 12) & 0x3F)
            b[2] = 0x80 | UInt8((v >> 6) & 0x3F); b[3] = 0x80 | UInt8(v & 0x3F); n = 4
        }
        write(utf8: b.span.extracting(0..<n))
    }

    /// Writes `value` as Rust's `format!` would with the matching specifier (FMT.md §2.2).
    @inlinable
    public mutating func write<T: FixedWidthInteger>(_ value: T, _ format: IntFormat = .decimal) {
        writeInteger(value, format, to: &self)
    }

    /// Writes `true` or `false`, as Rust's `{}` of a `bool`.
    @inlinable
    public mutating func write(_ value: Bool) {
        if value { write("true") } else { write("false") }
    }

    /// Writes a value's report: its `Display` (`{}`).
    @inlinable
    public mutating func write(_ value: borrowing some Reportable & ~Copyable) {
        value.report(to: &self)
    }

    /// Writes a value's debug report: its `Debug` (`{:?}`), where that differs from `Display`.
    @inlinable
    public mutating func write(debug value: borrowing some DebugReportable & ~Copyable) {
        value.debugReport(to: &self)
    }

    /// Writes a message (an interpolated `TextBuffer`), with its truncation mark if it was cut.
    @inlinable
    public mutating func write<let capacity: Int>(_ message: borrowing TextBuffer<capacity>) {
        message.write(to: &self)
    }

    /// Writes `count` copies of an ASCII byte (padding).
    @inlinable
    public mutating func write(repeating byte: UInt8, count: Int) {
        let chunk = InlineArray<16, UInt8>(repeating: byte)
        var left = count
        while left > 0 {
            let n = min(left, 16)
            write(utf8: chunk.span.extracting(0..<n))
            left -= n
        }
    }

    // MARK: Padded text: Rust's `{:<15}`, `{:>8}`, `{:15}` on strings and Display values.
    // The width counts Unicode scalars, as Rust's counts chars, and text defaults to
    // `.left`. Text longer than the width is written whole.

    @inlinable
    public mutating func write(_ text: StaticString, width: Int, align: Alignment = .left) {
        var c = CountingOutput()
        c.write(text)
        let pad = max(0, width - c.scalars)
        if align == .right { write(repeating: 32, count: pad) }
        write(text)
        if align == .left { write(repeating: 32, count: pad) }
    }

    @inlinable
    public mutating func write(utf8 bytes: Span<UInt8>, width: Int, align: Alignment = .left) {
        var c = CountingOutput()
        c.write(utf8: bytes)
        let pad = max(0, width - c.scalars)
        if align == .right { write(repeating: 32, count: pad) }
        write(utf8: bytes)
        if align == .left { write(repeating: 32, count: pad) }
    }

    /// The report is produced twice: once to measure it, once to write it. This always pads.
    /// Rust's `{:<15}` on a user `impl Display` pads only if that impl calls `f.pad`, and one
    /// that uses `write!(f, …)` ignores the width: use `width:` here only where the Rust impl
    /// honours it, and check the Rust output otherwise (some of these sites are ABI-visible).
    @inlinable
    public mutating func write(_ value: borrowing some Reportable & ~Copyable, width: Int, align: Alignment = .left) {
        var c = CountingOutput()
        value.report(to: &c)
        let pad = max(0, width - c.scalars)
        if align == .right { write(repeating: 32, count: pad) }
        value.report(to: &self)
        if align == .left { write(repeating: 32, count: pad) }
    }
}

/// Counts what is written and keeps none of it: sizes a buffer, or measures text for padding.
@frozen
public struct CountingOutput: TextOutput {
    @usableFromInline var bytesSeen: Int
    @usableFromInline var scalarsSeen: Int
    /// Bytes written so far.
    @inlinable public var count: Int { bytesSeen }
    /// Unicode scalars written so far (bytes that don't continue a UTF-8 sequence).
    @inlinable public var scalars: Int { scalarsSeen }

    @inlinable
    public init() { bytesSeen = 0; scalarsSeen = 0 }

    @inlinable
    public mutating func write(utf8: Span<UInt8>) {
        bytesSeen += utf8.count
        for i in 0..<utf8.count where utf8[i] & 0xC0 != 0x80 { scalarsSeen += 1 }
    }
}

/// Writes into memory the caller owns, such as a sysctl result or a device name, and never
/// marks or splits: text that doesn't fit is dropped from the first byte that doesn't, and
/// `isTruncated` says so, so the caller can fail (ENOMEM) as the Rust code did. This is the
/// sink for ABI-visible text of bounded size. Make one with `withBufferOutput(over:_:)`.
@safe
public struct BufferOutput: TextOutput, ~Copyable {
    @usableFromInline let start: UnsafeMutablePointer<UInt8>
    @usableFromInline let capacity: Int
    @usableFromInline var written: Int
    @usableFromInline var cut: Bool

    /// Bytes written.
    @inlinable public var count: Int { written }
    /// Whether some text did not fit.
    @inlinable public var isTruncated: Bool { cut }

    /// `start` must point to `capacity` writable bytes for as long as this value is used.
    @unsafe @inlinable
    public init(start: UnsafeMutablePointer<UInt8>, capacity: Int) {
        unsafe self.start = start
        self.capacity = capacity
        written = 0
        cut = false
    }

    @inlinable
    public mutating func write(utf8: Span<UInt8>) {
        guard !cut else { return }
        for i in 0..<utf8.count {
            guard written < capacity else { cut = true; return }
            // SAFETY: written < capacity, and the creator promised `capacity` writable bytes.
            unsafe start[written] = utf8[i]
            written += 1
        }
    }
}

/// Calls `body` with a `BufferOutput` over `buffer`, and returns its result with the bytes
/// written and whether text was dropped. The sink lives only inside `body`.
@inlinable
public func withBufferOutput<R, E: Error>(over buffer: inout MutableSpan<UInt8>,
                                          _ body: (inout BufferOutput) throws(E) -> R)
    throws(E) -> (result: R, count: Int, truncated: Bool) {
    let n = buffer.count
    return try buffer.withUnsafeMutableBufferPointer { (raw) throws(E) in
        // SAFETY: the buffer pointer is valid for `n` bytes for the duration of this closure, and
        // the sink does not outlive it. An empty buffer has no base address; with capacity 0
        // the placeholder is never dereferenced.
        let base = unsafe raw.baseAddress ?? UnsafeMutablePointer<UInt8>(bitPattern: 1)!
        var out = unsafe BufferOutput(start: base, capacity: n)
        let r = try body(&out)
        return (r, out.count, out.isTruncated)
    }
}

/// A growable byte array is a sink with no limit: for ABI-visible text that must never be cut.
extension UniqueArray: TextOutput where Element == UInt8 {
    @inlinable
    public mutating func write(utf8: Span<UInt8>) {
        // Grow geometrically: reserving the exact size on every write would go quadratic.
        if capacity < count + utf8.count { reserveCapacity(max(count + utf8.count, 2 * capacity, 16)) }
        for i in 0..<utf8.count { append(utf8[i]) }
    }
}
