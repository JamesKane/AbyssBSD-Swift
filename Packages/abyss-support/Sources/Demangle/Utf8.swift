// SPDX-License-Identifier: BSD-2-Clause
// Port of AbyssBSD-Rust lib/demangle/src/lib.rs (9a63d8e): the UTF-8 handling Rust gets from
// `str` and `[u8]::utf8_chunks`.
//
// Rust's `&str` is valid UTF-8 by construction, and the demanglers check it with
// `core::str::from_utf8` where they build one from symbol bytes. Swift has no such type in
// Embedded code, so the same checks are written here against `Span<UInt8>`, with Rust's
// exact rules: no overlong forms, no surrogates, nothing above U+10FFFF, and an invalid
// sequence is the longest prefix that could still have been valid (what `utf8_chunks`
// reports as one `invalid()` slice).

import Fmt

/// How decoding one UTF-8 sequence ended.
enum Utf8Kind {
    /// A whole scalar.
    case valid
    /// Ill-formed: `length` bytes are the maximal invalid prefix.
    case invalid
    /// The input ended inside a sequence that was valid so far (`error_len() == None`).
    case incomplete
}

/// The result of decoding at one position: `scalar` is meaningful only for `.valid`.
struct Utf8Step {
    var scalar: UInt32
    var length: Int
    var kind: Utf8Kind
}

/// Decodes the sequence that starts at `i` (which must be in bounds).
func decodeUtf8(_ b: Span<UInt8>, at i: Int) -> Utf8Step {
    let n = b.count
    let first = b[i]
    if first < 0x80 {
        return Utf8Step(scalar: UInt32(first), length: 1, kind: .valid)
    }
    if first >= 0xC2 && first <= 0xDF {
        guard i + 1 < n else { return Utf8Step(scalar: 0, length: 1, kind: .incomplete) }
        let c1 = b[i + 1]
        guard c1 & 0xC0 == 0x80 else { return Utf8Step(scalar: 0, length: 1, kind: .invalid) }
        return Utf8Step(scalar: UInt32(first & 0x1F) << 6 | UInt32(c1 & 0x3F), length: 2, kind: .valid)
    }
    if first >= 0xE0 && first <= 0xEF {
        guard i + 1 < n else { return Utf8Step(scalar: 0, length: 1, kind: .incomplete) }
        let c1 = b[i + 1]
        let ok: Bool
        if first == 0xE0 {
            ok = c1 >= 0xA0 && c1 <= 0xBF
        } else if first == 0xED {
            ok = c1 >= 0x80 && c1 <= 0x9F
        } else {
            ok = c1 >= 0x80 && c1 <= 0xBF
        }
        guard ok else { return Utf8Step(scalar: 0, length: 1, kind: .invalid) }
        guard i + 2 < n else { return Utf8Step(scalar: 0, length: 2, kind: .incomplete) }
        let c2 = b[i + 2]
        guard c2 & 0xC0 == 0x80 else { return Utf8Step(scalar: 0, length: 2, kind: .invalid) }
        let v = UInt32(first & 0x0F) << 12 | UInt32(c1 & 0x3F) << 6 | UInt32(c2 & 0x3F)
        return Utf8Step(scalar: v, length: 3, kind: .valid)
    }
    if first >= 0xF0 && first <= 0xF4 {
        guard i + 1 < n else { return Utf8Step(scalar: 0, length: 1, kind: .incomplete) }
        let c1 = b[i + 1]
        let ok: Bool
        if first == 0xF0 {
            ok = c1 >= 0x90 && c1 <= 0xBF
        } else if first == 0xF4 {
            ok = c1 >= 0x80 && c1 <= 0x8F
        } else {
            ok = c1 >= 0x80 && c1 <= 0xBF
        }
        guard ok else { return Utf8Step(scalar: 0, length: 1, kind: .invalid) }
        guard i + 2 < n else { return Utf8Step(scalar: 0, length: 2, kind: .incomplete) }
        let c2 = b[i + 2]
        guard c2 & 0xC0 == 0x80 else { return Utf8Step(scalar: 0, length: 2, kind: .invalid) }
        guard i + 3 < n else { return Utf8Step(scalar: 0, length: 3, kind: .incomplete) }
        let c3 = b[i + 3]
        guard c3 & 0xC0 == 0x80 else { return Utf8Step(scalar: 0, length: 3, kind: .invalid) }
        let v = UInt32(first & 0x07) << 18 | UInt32(c1 & 0x3F) << 12
            | UInt32(c2 & 0x3F) << 6 | UInt32(c3 & 0x3F)
        return Utf8Step(scalar: v, length: 4, kind: .valid)
    }
    return Utf8Step(scalar: 0, length: 1, kind: .invalid)
}

/// `core::str::from_utf8(s).is_ok()`.
func isValidUtf8(_ s: Span<UInt8>) -> Bool {
    var i = 0
    while i < s.count {
        let step = decodeUtf8(s, at: i)
        if step.kind != .valid { return false }
        i += step.length
    }
    return true
}

/// `char::is_control`: the Cc category.
func isControl(_ scalar: UInt32) -> Bool {
    scalar < 0x20 || (scalar >= 0x7F && scalar <= 0x9F)
}

/// The number of bytes `scalar` takes in UTF-8.
func utf8Length(_ scalar: UInt32) -> Int {
    if scalar < 0x80 { return 1 }
    if scalar < 0x800 { return 2 }
    if scalar < 0x1_0000 { return 3 }
    return 4
}

/// Writes `s` with control characters replaced by `?`, so a hostile symbol cannot inject
/// terminal escape sequences into a console, and with one `?` for each byte that is not part
/// of valid UTF-8 (Rust's `write_sanitized` for text that is known to be valid, and
/// `write_raw` for bytes that may not be).
func writeSanitized<O: TextOutput & ~Copyable>(_ s: Span<UInt8>, _ out: inout O) {
    var i = 0
    var run = 0
    while i < s.count {
        let step = decodeUtf8(s, at: i)
        if step.kind == .valid && !isControl(step.scalar) {
            i += step.length
            continue
        }
        if i > run { out.write(utf8: s.extracting(run..<i)) }
        out.write(byte: 0x3F)
        // A control character is one `?`; an invalid sequence is one `?` per byte.
        if step.kind != .valid && step.length > 1 { out.write(repeating: 0x3F, count: step.length - 1) }
        i += step.length
        run = i
    }
    if i > run { out.write(utf8: s.extracting(run..<i)) }
}
