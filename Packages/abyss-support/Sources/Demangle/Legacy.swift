// SPDX-License-Identifier: BSD-2-Clause
// Port of AbyssBSD-Rust lib/demangle/src/legacy.rs (9a63d8e).
//
// The legacy Rust mangling: an Itanium-style nested name
// `_ZN{len ident}E`, whose last element is usually the hash `h<16 hex>`.
//
// Identifier characters outside `[A-Za-z0-9_]` are escaped as `$..$`
// sequences (`$LT$` for `<`, `$u20$` for a space, ...) and `::` inside an
// element (as in `<a::B as c::D>`) is written `..`.
//
// Differences from Rust: slices are `(lo, hi)` index pairs into the symbol, and a `usize`
// that overflows `Int` (a length of 2^63 or more) is `invalid` like any length past the end.

import Fmt

/// Demangles `sym`, the part of a legacy symbol after `_ZN`.
func demangleLegacy<O: TextOutput & ~Copyable>(_ sym: Span<UInt8>, _ out: inout O) throws(Failure) {
    // Count the elements and find where the name ends.
    var count = 0
    var last = (lo: 0, hi: 0)
    var pos = 0
    while true {
        if pos >= sym.count { throw .invalid }
        if sym[pos] == 0x45 {  // 'E'
            pos += 1
            break
        }
        let elem = try element(sym, at: pos)
        last = elem
        pos = elem.hi
        count += 1
    }
    // Only a vendor suffix (`.llvm.1234`) may follow the name.
    if count == 0 || !(pos == sym.count || sym[pos] == 0x2E) { throw .invalid }
    let shown = count > 1 && isHash(sym.extracting(last.lo..<last.hi)) ? count - 1 : count

    try dryRunThenPrint(&out) { (live, out) throws(Failure) in
        var sink = Sink(live: live)
        var rest = 0
        var i = 0
        while i < shown {
            let elem = try element(sym, at: rest)
            rest = elem.hi
            if i > 0 { try sink.literal("::", &out) }
            try printElement(sym.extracting(elem.lo..<elem.hi), &sink, &out)
            i += 1
        }
    }
}

/// Splits one `decimal-length bytes` element off the front of `s[start...]`: the bounds of
/// its bytes. The next element starts at the upper bound.
private func element(_ s: Span<UInt8>, at start: Int) throws(Failure) -> (lo: Int, hi: Int) {
    var digitsEnd = start
    while digitsEnd < s.count && s[digitsEnd] >= 0x30 && s[digitsEnd] <= 0x39 { digitsEnd += 1 }
    if digitsEnd == start || s[start] == 0x30 { throw .invalid }
    var len = 0
    var i = start
    while i < digitsEnd {
        let (scaled, o1) = len.multipliedReportingOverflow(by: 10)
        let (sum, o2) = scaled.addingReportingOverflow(Int(s[i] - 0x30))
        if o1 || o2 { throw .invalid }
        len = sum
        i += 1
    }
    if len > s.count - digitsEnd { throw .invalid }
    return (digitsEnd, digitsEnd + len)
}

/// `h` followed by 16 hex digits.
private func isHash(_ elem: Span<UInt8>) -> Bool {
    guard elem.count == 17, elem[0] == 0x68 else { return false }
    var i = 1
    while i < 17 {
        let b = elem[i]
        let hex = (b >= 0x30 && b <= 0x39) || (b >= 0x61 && b <= 0x66) || (b >= 0x41 && b <= 0x46)
        if !hex { return false }
        i += 1
    }
    return true
}

private func printElement<O: TextOutput & ~Copyable>(
    _ elem: Span<UInt8>, _ sink: inout Sink, _ out: inout O
) throws(Failure) {
    let n = elem.count
    // A leading `_` protects an element that starts with an escape.
    var rest = n >= 2 && elem[0] == 0x5F && elem[1] == 0x24 ? 1 : 0
    while rest < n {
        let b = elem[rest]
        if b == 0x2E {  // '.'
            if rest + 1 < n && elem[rest + 1] == 0x2E {
                try sink.literal("::", &out)
                rest += 2
            } else {
                try sink.literal(".", &out)
                rest += 1
            }
        } else if b == 0x24 {  // '$'
            var close = rest + 1
            while close < n && elem[close] != 0x24 { close += 1 }
            if close >= n { throw .invalid }
            guard let c = unescape(elem.extracting((rest + 1)..<close)) else { throw .invalid }
            try sink.scalar(c, &out)
            rest = close + 1
        } else {
            var run = rest
            while run < n && elem[run] != 0x2E && elem[run] != 0x24 { run += 1 }
            let text = elem.extracting(rest..<run)
            if !isValidUtf8(text) { throw .invalid }
            try sink.text(text, &out)
            rest = run
        }
    }
}

/// The character a `$..$` escape body stands for.
private func unescape(_ esc: Span<UInt8>) -> UInt32? {
    let n = esc.count
    if n == 2 {
        switch (esc[0], esc[1]) {
        case (0x53, 0x50): return 0x40  // SP '@'
        case (0x42, 0x50): return 0x2A  // BP '*'
        case (0x52, 0x46): return 0x26  // RF '&'
        case (0x4C, 0x54): return 0x3C  // LT '<'
        case (0x47, 0x54): return 0x3E  // GT '>'
        case (0x4C, 0x50): return 0x28  // LP '('
        case (0x52, 0x50): return 0x29  // RP ')'
        default: break
        }
    }
    if n == 1 && esc[0] == 0x43 { return 0x2C }  // C ','
    if n >= 2 && n <= 7 && esc[0] == 0x75 {  // 'u' followed by 1 to 6 hex digits
        var v: UInt32 = 0
        var i = 1
        while i < n {
            let d = esc[i]
            let digit: UInt32
            if d >= 0x30 && d <= 0x39 {
                digit = UInt32(d - 0x30)
            } else if d >= 0x61 && d <= 0x66 {
                digit = UInt32(d - 0x61 + 10)
            } else if d >= 0x41 && d <= 0x46 {
                digit = UInt32(d - 0x41 + 10)
            } else {
                return nil
            }
            // At most six hex digits, so at most 0xFFFFFF: no overflow.
            v = v * 16 + digit
            i += 1
        }
        return Unicode.Scalar(v) == nil ? nil : v
    }
    return nil
}
