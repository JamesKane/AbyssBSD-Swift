// SPDX-License-Identifier: BSD-2-Clause
// Port of AbyssBSD-Rust lib/crypto/src/poly1305.rs (9a63d8e).
//
// Poly1305 (RFC 8439 §2.5), in constant time with five 26-bit limbs.
//
// Differences from Rust:
// - `Poly1305::new` is `init(key:)`; `TAG` is `Poly1305.tagLength`.
// - Limb arithmetic uses plain `+` and `*` on `UInt64`/`UInt32`, as Rust does: every limb
//   is below 2^27 after a carry and the radix-5 multipliers below 2^30, so no sum or product
//   can reach 2^64 (the design of the 26-bit representation). The final reduction's
//   `wrapping_*` calls are `&+`/`&-`.
// - `Poly1305` is `~Copyable` (Rust's is `Clone` and has a `Drop` that clears `r`, `pad`, `h`).
//   `clone()` is Rust's derived `Clone` (nothing in this module calls it now). Swift 6.4 cannot
//   write in `deinit` (see Crypto.swift): `finish` clears the key state on the way out (it is `mutating`) and
//   `zeroize()` does it on request.
// - The hand-written `Debug` is dropped (see Crypto.swift).

/// A MAC in progress.
///
/// A value dropped without `zeroize()` is not cleared, unlike Rust's `Drop`.
public struct Poly1305: ~Copyable {
    /// Bytes in a tag.
    public static let tagLength = 16

    private static let mask: UInt32 = 0x3ff_ffff

    var r: InlineArray<5, UInt32>
    var h: InlineArray<5, UInt32>
    var pad: InlineArray<4, UInt32>
    var buf: InlineArray<16, UInt8>
    var fill: Int

    /// The one-time key: r (clamped) then s.
    public init(key: borrowing InlineArray<32, UInt8>) {
        let k = key.span
        r = [
            loadLE32(k, 0) & 0x3ff_ffff,
            (loadLE32(k, 3) >> 2) & 0x3ff_ff03,
            (loadLE32(k, 6) >> 4) & 0x3ff_c0ff,
            (loadLE32(k, 9) >> 6) & 0x3f0_3fff,
            (loadLE32(k, 12) >> 8) & 0x00f_ffff,
        ]
        h = InlineArray(repeating: 0)
        pad = [loadLE32(k, 16), loadLE32(k, 20), loadLE32(k, 24), loadLE32(k, 28)]
        buf = InlineArray(repeating: 0)
        fill = 0
    }

    /// An independent copy of the state.
    public func clone() -> Poly1305 {
        var c = Poly1305(key: InlineArray(repeating: 0))
        c.r = r
        c.h = h
        c.pad = pad
        c.buf = buf
        c.fill = fill
        return c
    }

    /// Adds a block (`hibit` is 1 << 24 for a full one) and multiplies by r.
    private mutating func block(_ m: Span<UInt8>, _ o: Int, _ hibit: UInt32) {
        let mask = Poly1305.mask
        let r0 = UInt64(r[0]), r1 = UInt64(r[1]), r2 = UInt64(r[2])
        let r3 = UInt64(r[3]), r4 = UInt64(r[4])
        let s1 = r1 * 5, s2 = r2 * 5, s3 = r3 * 5, s4 = r4 * 5
        let h0 = UInt64(h[0]) + UInt64(loadLE32(m, o) & mask)
        let h1 = UInt64(h[1]) + UInt64((loadLE32(m, o + 3) >> 2) & mask)
        let h2 = UInt64(h[2]) + UInt64((loadLE32(m, o + 6) >> 4) & mask)
        let h3 = UInt64(h[3]) + UInt64((loadLE32(m, o + 9) >> 6) & mask)
        let h4 = UInt64(h[4]) + UInt64((loadLE32(m, o + 12) >> 8) | hibit)
        let d0 = h0 * r0 + h1 * s4 + h2 * s3 + h3 * s2 + h4 * s1
        var d1 = h0 * r1 + h1 * r0 + h2 * s4 + h3 * s3 + h4 * s2
        var d2 = h0 * r2 + h1 * r1 + h2 * r0 + h3 * s4 + h4 * s3
        var d3 = h0 * r3 + h1 * r2 + h2 * r1 + h3 * r0 + h4 * s4
        var d4 = h0 * r4 + h1 * r3 + h2 * r2 + h3 * r1 + h4 * r0
        let m64 = UInt64(mask)
        var c = d0 >> 26
        var n0 = d0 & m64
        d1 += c
        c = d1 >> 26
        let n1 = d1 & m64
        d2 += c
        c = d2 >> 26
        let n2 = d2 & m64
        d3 += c
        c = d3 >> 26
        let n3 = d3 & m64
        d4 += c
        c = d4 >> 26
        let n4 = d4 & m64
        n0 += c * 5
        c = n0 >> 26
        n0 &= m64
        let n1c = n1 + c
        h[0] = UInt32(truncatingIfNeeded: n0)
        h[1] = UInt32(truncatingIfNeeded: n1c)
        h[2] = UInt32(truncatingIfNeeded: n2)
        h[3] = UInt32(truncatingIfNeeded: n3)
        h[4] = UInt32(truncatingIfNeeded: n4)
    }

    public mutating func update(_ data: Span<UInt8>) {
        var pos = 0
        if fill != 0 {
            let n = min(16 - fill, data.count)
            var i = 0
            while i < n {
                buf[fill + i] = data[i]
                i += 1
            }
            fill += n
            pos = n
            if fill < 16 { return }
            let b = buf
            block(b.span, 0, 1 << 24)
            fill = 0
        }
        while pos + 16 <= data.count {
            block(data, pos, 1 << 24)
            pos += 16
        }
        let rest = data.count - pos
        var i = 0
        while i < rest {
            buf[i] = data[pos + i]
            i += 1
        }
        fill = rest
    }

    /// Pads what was added so far to a block boundary with zeros (the
    /// AEAD construction's padding).
    public mutating func pad16() {
        if fill != 0 {
            let zeros = InlineArray<16, UInt8>(repeating: 0)
            update(zeros.span.extracting(0..<16 - fill))
        }
    }

    public mutating func finish() -> InlineArray<16, UInt8> {
        if fill != 0 {
            var b = InlineArray<16, UInt8>(repeating: 0)
            var i = 0
            while i < fill {
                b[i] = buf[i]
                i += 1
            }
            b[fill] = 1
            block(b.span, 0, 0)
        }
        let mask = Poly1305.mask
        // Fully carry h.
        var hh = h
        var c = hh[1] >> 26
        hh[1] &= mask
        var i = 2
        while i < 5 {
            hh[i] += c
            c = hh[i] >> 26
            hh[i] &= mask
            i += 1
        }
        hh[0] += c * 5
        c = hh[0] >> 26
        hh[0] &= mask
        hh[1] += c
        // g = h + 5 - 2^130; take g if it did not borrow.
        var g = InlineArray<5, UInt32>(repeating: 0)
        var cc: UInt32 = 5
        i = 0
        while i < 4 {
            g[i] = hh[i] + cc
            cc = g[i] >> 26
            g[i] &= mask
            i += 1
        }
        g[4] = hh[4] &+ cc &- (1 << 26)
        let sel = (g[4] >> 31) &- 1
        i = 0
        while i < 5 {
            hh[i] = (hh[i] & ~sel) | (g[i] & sel)
            i += 1
        }
        // h mod 2^128, plus s.
        let w: InlineArray<4, UInt32> = [
            hh[0] | (hh[1] << 26),
            (hh[1] >> 6) | (hh[2] << 20),
            (hh[2] >> 12) | (hh[3] << 14),
            (hh[3] >> 18) | (hh[4] << 8),
        ]
        var out = InlineArray<16, UInt8>(repeating: 0)
        var f: UInt64 = 0
        i = 0
        while i < 4 {
            f = UInt64(w[i]) + UInt64(pad[i]) + (f >> 32)
            storeLE32(&out, 4 * i, UInt32(truncatingIfNeeded: f))
            i += 1
        }
        zeroize()
        return out
    }

    /// Clears the key and accumulator (what Rust's `Drop` does).
    public mutating func zeroize() {
        wipe(&r, to: InlineArray(repeating: 0))
        wipe(&pad, to: InlineArray(repeating: 0))
        wipe(&h, to: InlineArray(repeating: 0))
    }
}
