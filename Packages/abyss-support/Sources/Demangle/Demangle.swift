// SPDX-License-Identifier: BSD-2-Clause
// Port of AbyssBSD-Rust lib/demangle/src/lib.rs (9a63d8e).
//
// Rust symbol demangling for kernel panic backtraces.
//
// Turns a mangled symbol name, as found in an ELF symbol table, into the
// human-readable path a backtrace should show. Two manglings are understood:
//
// - **v0** (`_R...`, RFC 2603), the default for our toolchain. Output matches
//   the "alternate" form of the usual Rust demanglers: crate disambiguator
//   hashes are dropped, so `_RNvCs34uFkGXw8xg_1k5TABLE` prints `k::TABLE`.
// - **legacy** (`_ZN...E`), the older Itanium-like scheme. The trailing
//   `h<16 hex digits>` hash element is dropped and `$..$` escapes decoded.
//
// Anything else, and anything malformed, is printed verbatim, with bytes that
// are not UTF-8 shown as `?`. Control characters are shown as `?` in all
// output. Symbol names are untrusted input: parsing is
// bounds checked, recursion depth and total work are capped, and nothing here
// panics or allocates. Before a demangled name is printed it is first parsed
// in a dry run that writes nothing, so a malformed symbol never produces a
// half-printed name followed by the raw fallback.
//
// Differences from Rust:
// - The output is a `TextOutput`, whose `write` cannot fail, so `demangle` returns nothing
//   and Rust's `fmt::Error` path (and its `writer_errors_propagate` test) has no Swift form.
//   The internal `Error::Fmt` case is gone with it, and `Error` is `Failure`.
// - `&[u8]` is `Span<UInt8>`. Rust's `Demangled` (a `Display` adapter over a borrowed slice)
//   cannot be a `Reportable` in Embedded code, because a `Reportable` must be escapable and
//   a `Span` is not. `TextOutput.write(demangled:)` is the Embedded form; the host-only
//   `Demangled` owns a copy of the bytes and is `Reportable`.
// - Width: Rust's `Display` impl writes straight to the formatter and ignores `{:>6}`. Fmt's
//   `write(_:width:align:)` always pads a `Reportable`, so a padded `Demangled` differs from
//   Rust; callers must not pass `width:` for one. `write(demangled:)` has no width parameter.
// - `char::escape_debug` (string and char constants) has no Embedded equivalent: its
//   "printable" and "grapheme extend" tables are Rust's, so EscapeTable.swift holds the
//   resulting ranges, generated from the Rust standard library (Rust 1.99.0).
// - `u128` constant arithmetic is done on the hex text directly (see V0.swift), so the module
//   needs no 128-bit division.
// - `#![forbid(unsafe_code)]` holds: the module has no `unsafe`.

import Fmt

/// Why a demangling attempt was abandoned (internal).
enum Failure: Error {
    /// The symbol does not follow the grammar.
    case invalid
    /// Valid so far, but deeper, longer or more work than the caps allow.
    case tooComplex
}

/// Writes the demangled form of `sym` to `out`.
///
/// v0 and legacy Rust symbols are demangled (see the module documentation);
/// anything else, or a symbol that fails to parse or exceeds the internal
/// complexity caps, is written raw with non-UTF-8 bytes replaced by `?`.
public func demangle<O: TextOutput & ~Copyable>(_ sym: Span<UInt8>, to out: inout O) {
    do throws(Failure) {
        let v0 = v0PrefixLength(sym)
        if v0 > 0 {
            try demangleV0(sym.extracting(v0...), &out)
            return
        }
        let legacy = legacyPrefixLength(sym)
        if legacy > 0 {
            try demangleLegacy(sym.extracting(legacy...), &out)
            return
        }
        throw .invalid
    } catch {
        // `.invalid` and `.tooComplex` both fall back to the raw symbol.
        writeSanitized(sym, &out)
    }
}

extension TextOutput where Self: ~Copyable {
    /// Writes the demangled form of `sym`: Rust's `format_args!("{}", Demangled(sym))`. There is no padded
    /// form of this method.
    @inlinable
    public mutating func write(demangled sym: Span<UInt8>) {
        demangle(sym, to: &self)
    }
}

#if !hasFeature(Embedded)
/// [`Reportable`] adapter: `Demangled(name).reportedText` is what `demangle` writes.
public struct Demangled: Sendable, Hashable, Reportable {
    public var bytes: [UInt8]

    public init(_ bytes: [UInt8]) { self.bytes = bytes }

    public func report(to out: inout some TextOutput & ~Copyable) {
        demangle(bytes.span, to: &out)
    }
}
#endif

/// 2 or 3 if `sym` starts with `_R` or `__R`, else 0.
private func v0PrefixLength(_ sym: Span<UInt8>) -> Int {
    let n = sym.count
    if n >= 2 && sym[0] == 0x5F && sym[1] == 0x52 { return 2 }
    if n >= 3 && sym[0] == 0x5F && sym[1] == 0x5F && sym[2] == 0x52 { return 3 }
    return 0
}

/// 3 or 4 if `sym` starts with `_ZN` or `__ZN`, else 0.
private func legacyPrefixLength(_ sym: Span<UInt8>) -> Int {
    let n = sym.count
    if n >= 3 && sym[0] == 0x5F && sym[1] == 0x5A && sym[2] == 0x4E { return 3 }
    if n >= 4 && sym[0] == 0x5F && sym[1] == 0x5F && sym[2] == 0x5A && sym[3] == 0x4E { return 4 }
    return 0
}
