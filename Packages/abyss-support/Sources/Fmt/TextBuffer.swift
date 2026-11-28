// SPDX-License-Identifier: BSD-2-Clause
// New: messages built by string interpolation, with no allocation (docs/design/FMT.md §2.3).
//
//     kprintln("cpu \(cpu) up, stack at \(top, .prefixedHex(pad: 18))")
//
// The literal segments are StaticStrings, and each interpolation writes into an inline
// buffer, so building a message allocates nothing (probed on 6.4.0, both arches). On
// overflow the text is cut at a UTF-8 boundary and ends in "…": a log line is cut short,
// never lost. ABI-visible text must not go through a TextBuffer (PORTING_SPEC §4.3).

/// A fixed-capacity text buffer: a sink, and a string-interpolation target.
@frozen
public struct TextBuffer<let capacity: Int>: TextOutput, ExpressibleByStringInterpolation {
    public typealias StringLiteralType = StaticString

    @usableFromInline var storage: InlineArray<capacity, UInt8>
    @usableFromInline var stored: Int
    @usableFromInline var cut: Bool
    /// Bytes stored (at most `capacity`).
    @inlinable public var count: Int { stored }
    /// Whether some text did not fit.
    @inlinable public var isTruncated: Bool { cut }

    @inlinable
    public init() {
        storage = InlineArray(repeating: 0)
        stored = 0
        cut = false
    }

    @inlinable
    public init(stringLiteral text: StaticString) {
        self.init()
        write(text)
    }

    @inlinable
    public init(stringInterpolation: Interpolation) {
        self = stringInterpolation.buffer
    }

    @inlinable
    public mutating func write(utf8: Span<UInt8>) {
        guard !cut else { return }
        for i in 0..<utf8.count {
            guard stored < capacity else { cut = true; return }
            storage[stored] = utf8[i]
            stored += 1
        }
    }

    /// The bytes that `write(to:)` sends: all of them, or, when truncated, as many as fit
    /// before the 3-byte "…" without splitting a UTF-8 sequence. A buffer too small for the
    /// mark keeps what fits, unmarked.
    @inlinable
    var keptCount: Int {
        guard isTruncated else { return count }
        let n = capacity >= 3 ? capacity - 3 : capacity
        // Find the last lead byte before n; keep its sequence only if it ends by n.
        var i = n - 1
        while i >= 0, storage[i] & 0xC0 == 0x80 { i -= 1 }
        guard i >= 0 else { return 0 }
        let lead = storage[i]
        let length = lead < 0x80 ? 1 : lead < 0xE0 ? 2 : lead < 0xF0 ? 3 : 4
        return i + length <= n ? n : i
    }

    /// Sends the text to `out`, ending in "…" if it was truncated.
    @inlinable
    public func write(to out: inout some TextOutput & ~Copyable) {
        out.write(utf8: storage.span.extracting(0..<keptCount))
        if isTruncated, capacity >= 3 { out.write("…") }
    }

    /// Calls `body` with the bytes `write(to:)` sends, without the truncation mark: all of
    /// them, or, when truncated, the part kept before the mark, never ending in a split
    /// UTF-8 sequence.
    @inlinable
    public func withBytes<R, E: Error>(_ body: (Span<UInt8>) throws(E) -> R) throws(E) -> R {
        try body(storage.span.extracting(0..<keptCount))
    }

    /// The interpolation: literal segments and values, written into the buffer as they come.
    @frozen
    public struct Interpolation: StringInterpolationProtocol {
        public typealias StringLiteralType = StaticString

        @usableFromInline var buffer: TextBuffer

        @inlinable
        public init(literalCapacity: Int, interpolationCount: Int) { buffer = TextBuffer() }

        @inlinable
        public mutating func appendLiteral(_ literal: StaticString) { buffer.write(literal) }

        /// `\(n)`, `\(n, .prefixedHex(pad: 10))`
        @inlinable
        public mutating func appendInterpolation<T: FixedWidthInteger>(_ value: T, _ format: IntFormat = .decimal) {
            buffer.write(value, format)
        }

        @inlinable
        public mutating func appendInterpolation(_ text: StaticString) { buffer.write(text) }

        @inlinable
        public mutating func appendInterpolation(_ value: Bool) { buffer.write(value) }

        /// `\(utf8: name)`: UTF-8 bytes, such as a name read from disk.
        @inlinable
        public mutating func appendInterpolation(utf8 bytes: Span<UInt8>) { buffer.write(utf8: bytes) }

        /// `\(value)` for a `Reportable` (Display, or the only Debug).
        @inlinable
        public mutating func appendInterpolation(_ value: borrowing some Reportable & ~Copyable) {
            value.report(to: &buffer)
        }

        /// `\(debug: value)`: `{:?}` where it differs from `{}`.
        @inlinable
        public mutating func appendInterpolation(debug value: borrowing some DebugReportable & ~Copyable) {
            value.debugReport(to: &buffer)
        }

        /// `\(name, width: 15)`: `{:<15}` (text pads on the right unless `align: .right`).
        @inlinable
        public mutating func appendInterpolation(_ text: StaticString, width: Int, align: Alignment = .left) {
            buffer.write(text, width: width, align: align)
        }

        @inlinable
        public mutating func appendInterpolation(utf8 bytes: Span<UInt8>, width: Int, align: Alignment = .left) {
            buffer.write(utf8: bytes, width: width, align: align)
        }

        @inlinable
        public mutating func appendInterpolation(_ value: borrowing some Reportable & ~Copyable, width: Int,
                                                 align: Alignment = .left) {
            buffer.write(value, width: width, align: align)
        }

        /// `\(c)` for a `Unicode.Scalar`: Rust's `char`.
        @inlinable
        public mutating func appendInterpolation(scalar: Unicode.Scalar) { buffer.write(scalar: scalar) }

        /// `\(message)`: another message, with its truncation mark if it was cut.
        @inlinable
        public mutating func appendInterpolation<let n: Int>(_ message: borrowing TextBuffer<n>) {
            buffer.write(message)
        }
    }
}

/// A console line or a short error text.
public typealias Message = TextBuffer<256>
/// The few longer reports (panic dumps, register sets).
public typealias LongMessage = TextBuffer<1024>
