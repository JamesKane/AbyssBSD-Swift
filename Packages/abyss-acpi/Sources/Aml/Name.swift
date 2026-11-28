// SPDX-License-Identifier: BSD-2-Clause
// Port of AbyssBSD-Rust lib/aml/src/name.rs (9a63d8e).
//
// Names (ACPI 6.5 §5.3, §20.2.2): four-character name segments, the
// relative or absolute name strings AML encodes, and absolute paths.
//
// Behavior reference: `sys/contrib/dev/acpica/components/namespace/nsaccess.c`
// (observable search rules only).
//
// Differences from Rust:
// - `NameSeg` holds its four bytes as a big-endian `UInt32` (first character most significant),
//   so equality, hashing and ordering are the integer ones and agree with the derived
//   `[u8; 4]` ones. Rust's `NameSeg(bytes)` is `init(bytes:)`, `from_aml` is `init?(aml:)`,
//   `from_str_padded` is `init?(padded:)` (a `Span<UInt8>` of UTF-8; host builds add a `String`
//   overload), `ROOT` is `NameSeg.root`.
// - `as_str` is `report(to:)`. Rust shows "????" for a segment that is not valid UTF-8, which
//   only an unvalidated `init(bytes:)` can hold; here that is any byte of 0x80 or more
//   (a valid multi-byte sequence in a segment is shown as "????" too).
// - `Debug` equals `Display` for `NameSeg`, `NameString` and `AmlPath` (hand-written in Rust), so
//   one `Reportable` conformance serves both. `Anchor`'s derived `Debug` is dropped (nothing
//   formats it).
// - `NameString.segs` is a `TryArray<NameSeg>` (Rust's stream.rs, lib/aml#2, `try_reserve_exact`s
//   it: ADR-0009); `parse` keeps Rust's infallible `push` by trapping on a failed reserve, and
//   `clone()` traps likewise. `AmlPath.segments` is a `UniqueArray` (never fallibly grown in Rust).
// - `NameString` and `AmlPath` own arrays, so they are `~Copyable`: Rust's `.clone()`
//   is `clone()`, and `==` and `<` work on borrowed values (SE-0499). `Hash` is not provided
//   (no consumer: the baseline hashes `NameSeg` and `NodeId`, never the paths).
// - `AmlPath.0` is `segments`. `to_text` is `reportedText` (host) or `report(to:)`.
// - `NameString.parse` and `AmlPath.parse` take a `Span<UInt8>` of UTF-8 (host: `String`).
// - Every `Vec::push` is an infallible append: allocation failure traps (see Aml.swift).

import Alloc
import Fmt

/// One four-character name segment, padded with `_` (`_SB_`, `PCI0`).
public struct NameSeg: Sendable, Hashable, Comparable, BitwiseCopyable {
    /// The four bytes, first character most significant.
    public var rawValue: UInt32

    /// The unvalidated segment of these bytes (Rust's `NameSeg(bytes)`).
    public init(bytes b: InlineArray<4, UInt8>) {
        rawValue = UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3])
    }

    private init(raw: UInt32) { rawValue = raw }

    /// The root's segment, which has no name of its own.
    public static let root = NameSeg(raw: 0x5C5F_5F5F)

    /// The segment's four bytes.
    public var bytes: InlineArray<4, UInt8> {
        var out = InlineArray<4, UInt8>(repeating: 0)
        out[0] = UInt8(truncatingIfNeeded: rawValue >> 24)
        out[1] = UInt8(truncatingIfNeeded: rawValue >> 16)
        out[2] = UInt8(truncatingIfNeeded: rawValue >> 8)
        out[3] = UInt8(truncatingIfNeeded: rawValue)
        return out
    }

    /// The `i`th byte, `0 <= i < 4`.
    public subscript(i: Int) -> UInt8 {
        precondition(i >= 0 && i < 4, "NameSeg index out of range")
        return UInt8(truncatingIfNeeded: rawValue >> UInt32(24 - 8 * i))
    }

    /// Validates a segment read from AML: a lead character `A`–`Z` or `_`,
    /// then three of `A`–`Z`, `0`–`9`, `_`.
    public init?(aml b: InlineArray<4, UInt8>) {
        if !isLeadChar(b[0]) || !isNameChar(b[1]) || !isNameChar(b[2]) || !isNameChar(b[3]) {
            return nil
        }
        self.init(bytes: b)
    }

    /// Parses an ASL-style segment of one to four characters, padding with
    /// `_` (`"_SB"` → `_SB_`).
    public init?(padded s: Span<UInt8>) {
        if s.count == 0 || s.count > 4 { return nil }
        var seg = InlineArray<4, UInt8>(repeating: 0x5F)
        var i = 0
        while i < s.count {
            seg[i] = s[i]
            i += 1
        }
        self.init(aml: seg)
    }

    public static func < (a: NameSeg, b: NameSeg) -> Bool { a.rawValue < b.rawValue }
}

extension NameSeg: Reportable {
    public func report(to out: inout some TextOutput & ~Copyable) {
        // Segments are validated ASCII except `root`, which is ASCII too.
        if self[0] >= 0x80 || self[1] >= 0x80 || self[2] >= 0x80 || self[3] >= 0x80 {
            out.write("????")
            return
        }
        out.write(byte: self[0])
        out.write(byte: self[1])
        out.write(byte: self[2])
        out.write(byte: self[3])
    }
}

/// True for a character that may start a name segment.
public func isLeadChar(_ c: UInt8) -> Bool {
    (c >= 0x41 && c <= 0x5A) || c == 0x5F
}

func isNameChar(_ c: UInt8) -> Bool {
    isLeadChar(c) || (c >= 0x30 && c <= 0x39)
}

/// True for a byte that begins a `NameString` in AML: a lead character,
/// the root or parent prefix, or a dual or multi name prefix.
public func startsNameString(_ c: UInt8) -> Bool {
    isLeadChar(c) || c == 0x5C || c == 0x5E || c == 0x2E || c == 0x2F
}

/// Where a name string starts its resolution.
public enum Anchor: Sendable, Equatable, BitwiseCopyable {
    /// From the root (`\`).
    case root
    /// From the current scope after going up this many levels (`^^`).
    /// Zero levels with one segment uses the upward search rule.
    case relative(UInt16)
}

/// Splits UTF-8 text at `.` from `start`, calling `body` with each part (Rust's
/// `str::split('.')`: an empty text is one empty part, and a trailing dot leaves a trailing
/// empty part).
func splitDots<E: Error>(_ s: Span<UInt8>, from start: Int,
                         _ body: (Span<UInt8>) throws(E) -> Void) throws(E) {
    var partStart = start
    var i = start
    while i <= s.count {
        if i == s.count || s[i] == 0x2E {
            try body(s.extracting(partStart..<i))
            partStart = i + 1
        }
        i += 1
    }
}

/// A name as AML encodes it: an anchor and zero or more segments. Zero
/// segments is the null name (or a bare prefix such as `\`).
public struct NameString: ~Copyable {
    /// Where resolution starts.
    public var anchor: Anchor
    /// The segments, outermost first.
    public var segs: TryArray<NameSeg>

    public init(anchor: Anchor, segs: consuming TryArray<NameSeg>) {
        self.anchor = anchor
        self.segs = segs
    }

    /// Rust's `.clone()`.
    public func clone() -> NameString {
        var out = TryArray<NameSeg>()
        do { try out.append(copying: segs.span) } catch { fatalError("NameString.clone: out of memory") }
        return NameString(anchor: anchor, segs: out)
    }

    /// True for a single segment without a prefix: the only form that
    /// searches parent scopes (ACPI 6.5 §5.3).
    public var usesSearchRules: Bool {
        anchor == .relative(0) && segs.count == 1
    }

    /// Parses ASL text such as `\_SB.PCI0`, `^^FOO`, or `_STA`. Segments
    /// shorter than four characters are padded with `_`.
    ///
    /// - Throws: `AmlError.invalidName` for text that is not a valid name.
    public static func parse(_ s: Span<UInt8>) throws(AmlError) -> NameString {
        var anchor = Anchor.root
        var restStart = 0
        if s.count > 0 && s[0] == 0x5C {
            restStart = 1
        } else {
            var up = 0
            while up < s.count && s[up] == 0x5E { up += 1 }
            guard let up16 = UInt16(exactly: up) else { throw .invalidName }
            anchor = .relative(up16)
            restStart = up
        }
        var segs = TryArray<NameSeg>()
        if restStart < s.count {
            try splitDots(s, from: restStart) { (part) throws(AmlError) in
                guard let seg = NameSeg(padded: part) else { throw .invalidName }
                // Rust's `Vec::push` aborts; lib/aml#2's stream.rs `try_reserve_exact`s `segs`.
                do { try segs.tryAppend(seg) } catch { fatalError("NameString.parse: out of memory") }
            }
        }
        return NameString(anchor: anchor, segs: segs)
    }
}

extension NameString: Equatable {
    public static func == (a: borrowing NameString, b: borrowing NameString) -> Bool {
        a.anchor == b.anchor && a.segs == b.segs
    }
}

extension NameString: Reportable {
    public func report(to out: inout some TextOutput & ~Copyable) {
        switch anchor {
        case .root: out.write("\\")
        case .relative(let n):
            var k: UInt16 = 0
            while k < n {
                out.write("^")
                k += 1
            }
        }
        var i = 0
        while i < segs.count {
            if i > 0 { out.write(".") }
            out.write(segs[i])
            i += 1
        }
    }
}

/// An absolute path in the namespace: the segments from the root down.
/// The root itself is the empty path, displayed as `\`.
public struct AmlPath: ~Copyable {
    /// The segments, outermost first (Rust's `.0`).
    public var segments: UniqueArray<NameSeg>

    /// The root path.
    public init() { segments = UniqueArray() }

    public init(segments: consuming UniqueArray<NameSeg>) { self.segments = segments }

    /// Rust's `.clone()`.
    public func clone() -> AmlPath { AmlPath(segments: segments.clone()) }

    /// Parses an absolute ASL path such as `\_SB.PCI0` (the leading `\` is
    /// optional).
    ///
    /// - Throws: `AmlError.invalidName` for text that is not an absolute name.
    public static func parse(_ s: Span<UInt8>) throws(AmlError) -> AmlPath {
        let start = (s.count > 0 && s[0] == 0x5C) ? 1 : 0
        if start < s.count && s[start] == 0x5E { throw .invalidName }
        let n = try NameString.parse(s.extracting(start..<s.count))
        var out = UniqueArray<NameSeg>(capacity: n.segs.count)
        var i = 0
        while i < n.segs.count {
            out.append(n.segs[i])
            i += 1
        }
        return AmlPath(segments: out)
    }

    /// The last segment, or `nil` for the root.
    public var last: NameSeg? {
        segments.count == 0 ? nil : segments[segments.count - 1]
    }
}

extension AmlPath: Equatable {
    public static func == (a: borrowing AmlPath, b: borrowing AmlPath) -> Bool {
        a.segments == b.segments
    }
}

extension AmlPath: Comparable {
    /// Lexicographic by segment, as `Vec<NameSeg>`'s `Ord`.
    public static func < (a: borrowing AmlPath, b: borrowing AmlPath) -> Bool {
        var i = 0
        while i < a.segments.count && i < b.segments.count {
            if a.segments[i] != b.segments[i] { return a.segments[i] < b.segments[i] }
            i += 1
        }
        return a.segments.count < b.segments.count
    }
}

extension AmlPath: Reportable {
    public func report(to out: inout some TextOutput & ~Copyable) {
        out.write("\\")
        var i = 0
        while i < segments.count {
            if i > 0 { out.write(".") }
            out.write(segments[i])
            i += 1
        }
    }
}

#if !hasFeature(Embedded)
extension NameSeg {
    /// `init?(padded:)` of host text.
    public init?(padded s: String) {
        let bytes = Array(s.utf8)
        self.init(padded: bytes.span)
    }
}

extension NameString {
    /// `parse` of host text.
    public static func parse(_ s: String) throws(AmlError) -> NameString {
        let bytes = Array(s.utf8)
        return try parse(bytes.span)
    }
}

extension AmlPath {
    /// `parse` of host text.
    public static func parse(_ s: String) throws(AmlError) -> AmlPath {
        let bytes = Array(s.utf8)
        return try parse(bytes.span)
    }
}
#endif
