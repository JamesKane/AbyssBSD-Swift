// SPDX-License-Identifier: BSD-2-Clause
// Port of AbyssBSD-Rust lib/demangle/src/v0.rs (9a63d8e): `punycode_decode`.
//
// Differences from Rust: characters are Unicode scalar values in a `UInt32` buffer, and the
// buffer is an `InlineArray<128, UInt32>` (Rust's `[char; MAX_PUNYCODE_CHARS]`). Every
// `checked_*` is `*ReportingOverflow`.

/// Longest punycode-decoded identifier, in characters.
let maxPunycodeChars = 128

private func add(_ a: UInt32, _ b: UInt32) -> UInt32? {
    let (v, o) = a.addingReportingOverflow(b)
    return o ? nil : v
}

private func mul(_ a: UInt32, _ b: UInt32) -> UInt32? {
    let (v, o) = a.multipliedReportingOverflow(by: b)
    return o ? nil : v
}

/// RFC 3492 punycode decoding (with `_` as the delimiter, already split off)
/// into `buf`. The number of characters, or `nil` if malformed or longer than the buffer.
func punycodeDecode(
    _ ascii: Span<UInt8>, _ puny: Span<UInt8>, _ buf: inout InlineArray<128, UInt32>
) -> Int? {
    let base: UInt32 = 36
    let tMin: UInt32 = 1
    let tMax: UInt32 = 26

    var len = 0
    var a = 0
    while a < ascii.count {
        let b = ascii[a]
        if b >= 0x80 { return nil }
        if len >= maxPunycodeChars { return nil }
        buf[len] = UInt32(b)
        len += 1
        a += 1
    }

    var n: UInt32 = 0x80
    var i: UInt32 = 0
    var bias: UInt32 = 72
    var at = 0
    var first = true
    while at < puny.count {
        let oldI = i
        var w: UInt32 = 1
        var k = base
        while true {
            if at >= puny.count { return nil }
            let c = puny[at]
            at += 1
            let d: UInt32
            if c >= 0x61 && c <= 0x7A {
                d = UInt32(c - 0x61)
            } else if c >= 0x30 && c <= 0x39 {
                d = UInt32(c - 0x30) + 26
            } else {
                return nil
            }
            guard let dw = mul(d, w), let ni = add(i, dw) else { return nil }
            i = ni
            let t: UInt32
            if k <= bias {
                t = tMin
            } else {
                guard let hi = add(bias, tMax) else { return nil }
                t = k >= hi ? tMax : k - bias
            }
            if d < t { break }
            guard let nw = mul(w, base - t), let nk = add(k, base) else { return nil }
            w = nw
            k = nk
        }
        len += 1
        guard let len32 = UInt32(exactly: len) else { return nil }

        // Bias adaptation.
        guard i >= oldI else { return nil }
        var delta = i - oldI
        delta /= first ? 700 : 2
        first = false
        guard let d2 = add(delta, delta / len32) else { return nil }
        delta = d2
        var kk: UInt32 = 0
        while delta > ((base - tMin) * tMax) / 2 {
            delta /= base - tMin
            guard let nk = add(kk, base) else { return nil }
            kk = nk
        }
        guard let denom = add(delta, 38) else { return nil }
        // `delta` is at most 455 here, so `(base - tMin + 1) * delta` cannot overflow.
        guard let nb = add(kk, ((base - tMin + 1) * delta) / denom) else { return nil }
        bias = nb

        guard let nn = add(n, i / len32) else { return nil }
        n = nn
        i %= len32
        guard Unicode.Scalar(n) != nil else { return nil }
        let pos = Int(i)
        // Insert `n` at `pos`, shifting the tail right by one. Rust's `get_mut(at..len)?`
        // fails when `len` is past the buffer.
        if len > maxPunycodeChars { return nil }
        var j = len - 1
        while j > pos {
            buf[j] = buf[j - 1]
            j -= 1
        }
        buf[pos] = n
        i = i + 1  // i < len32 <= 128 here, so no overflow
    }
    return len
}
