// SPDX-License-Identifier: BSD-2-Clause
// New: the replacement for Rust's Display and Debug (docs/design/FMT.md §2.4).
//
// Embedded Swift has no reflection, so `#[derive(Debug)]` becomes a hand-written report
// (owner's decision, 2026-11-28): an enum's is a `switch` over its case names. The output of
// a Debug report is for logs, so it needs to be readable, not identical to Rust's. A Display
// report whose text is ABI-visible must match Rust byte for byte.

/// A value that can describe itself as text: Rust's `Display` (`{}`), or its `Debug` (`{:?}`)
/// when the type has only one of them.
public protocol Reportable: ~Copyable {
    func report(to out: inout some TextOutput & ~Copyable)
}

/// A type whose `Debug` (`{:?}`) differs from its `Display`: both reports, one name for the
/// second everywhere (`\(debug: x)`, `out.write(debug: x)`), so slices don't each invent one.
public protocol DebugReportable: ~Copyable {
    func debugReport(to out: inout some TextOutput & ~Copyable)
}

#if !hasFeature(Embedded)
/// Collects text into an array (host only; the kernel has no String).
public struct HostText: TextOutput {
    public var bytes: [UInt8] = []
    public init() {}
    public mutating func write(utf8: Span<UInt8>) {
        for i in 0..<utf8.count { bytes.append(utf8[i]) }
    }
    public var string: String { String(decoding: bytes, as: UTF8.self) }
}

extension DebugReportable where Self: ~Copyable {
    /// The debug report as a String, for host tests (Rust's `format!("{:?}", x)`).
    public var debugReportedText: String {
        var text = HostText()
        debugReport(to: &text)
        return text.string
    }
}

extension Reportable where Self: ~Copyable {
    /// The report as a String, for host tests (Rust's `format!("{}", x)`). A generic
    /// extension can't add a `CustomStringConvertible` conformance, so this is a property.
    public var reportedText: String {
        var text = HostText()
        report(to: &text)
        return text.string
    }
}

extension TextBuffer {
    /// The text as `write(to:)` sends it, for host tests.
    public var string: String {
        var text = HostText()
        write(to: &text)
        return text.string
    }
}
#endif
