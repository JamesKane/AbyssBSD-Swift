// SPDX-License-Identifier: BSD-2-Clause
// Port of AbyssBSD-Rust lib/demangle/src/sink.rs (9a63d8e).
//
// Bounded output sink shared by the demanglers, and the dry-run-then-print
// driver that keeps a malformed symbol from being half printed.
//
// Differences from Rust:
// - Rust's `Sink` holds an `Option<&mut dyn fmt::Write>`; a Swift struct cannot hold an
//   `inout`, and Embedded code has no `dyn`. A `Sink` here only counts, and carries `live`:
//   every write takes the real output as an `inout` argument and forwards to it when `live`.
//   The dry run passes the same output and never touches it.
// - `Sink::fmt(format_args!)` is split into the pieces the callers format: `number`,
//   `decimal(hex:)` and the escape writers in V0.swift. The cap is still checked on the
//   running total, so the same symbols fail.
// - The output cannot fail (`TextOutput.write` does not throw), so the `Fmt` error and the
//   sink's `err` slot are gone.

import Fmt

/// Longest demangled name we are willing to produce. Backrefs let a short
/// symbol describe an exponentially long name; anything past this falls back
/// to the raw symbol.
let maxOutput = 16 * 1024

/// Counts what is written and forwards it to the real output when `live`.
struct Sink: ~Copyable {
    var length = 0
    let live: Bool

    init(live: Bool) { self.live = live }

    /// Counts `n` more bytes, failing once the total exceeds `maxOutput`.
    mutating func count(_ n: Int) throws(Failure) {
        // `length` stays at or below `maxOutput` between calls, and `n` is a length that
        // already exists in memory, so the sum cannot overflow.
        length += n
        if length > maxOutput { throw .tooComplex }
    }

    /// Writes an ASCII literal that holds no control characters.
    mutating func literal<O: TextOutput & ~Copyable>(_ s: StaticString, _ out: inout O) throws(Failure) {
        try count(s.utf8CodeUnitCount)
        if live { out.write(s) }
    }

    /// Writes UTF-8 text, control characters shown as `?`.
    mutating func text<O: TextOutput & ~Copyable>(_ s: Span<UInt8>, _ out: inout O) throws(Failure) {
        try count(s.count)
        if live { writeSanitized(s, &out) }
    }

    /// Writes one character (a valid scalar value).
    mutating func scalar<O: TextOutput & ~Copyable>(_ v: UInt32, _ out: inout O) throws(Failure) {
        try count(utf8Length(v))
        guard live else { return }
        if isControl(v) {
            out.write(byte: 0x3F)
        } else if let s = Unicode.Scalar(v) {
            out.write(scalar: s)
        } else {
            out.write(byte: 0x3F)
        }
    }

    /// Writes `value` in decimal, or in lowercase hex without a prefix.
    mutating func number<O: TextOutput & ~Copyable>(_ value: UInt64, hex: Bool = false, _ out: inout O) throws(Failure) {
        var digits = InlineArray<20, UInt8>(repeating: 0)
        var at = 20
        var v = value
        let radix: UInt64 = hex ? 16 : 10
        repeat {
            let d = UInt8(truncatingIfNeeded: v % radix)
            at -= 1
            digits[at] = d < 10 ? 0x30 + d : 0x61 + (d - 10)
            v /= radix
        } while v != 0
        try count(20 - at)
        if live { out.write(utf8: digits.span.extracting(at..<20)) }
    }
}

/// Runs `pass(false, out)` once as a dry run that counts and writes nothing and, if that
/// succeeds, `pass(true, out)` again to print. `pass` must be deterministic.
func dryRunThenPrint<O: TextOutput & ~Copyable>(
    _ out: inout O,
    _ pass: (_ live: Bool, _ out: inout O) throws(Failure) -> Void
) throws(Failure) {
    try pass(false, &out)
    try pass(true, &out)
}
