// SPDX-License-Identifier: MIT
// Port of AbyssBSD-Rust lib/crypto/src/ghash.rs (9a63d8e).
// Copyright (c) 2016 Thomas Pornin <pornin@bolet.org>
// Copyright (c) 2026 The AbyssBSD Project
//
// GHASH (NIST SP 800-38D §6.4) in constant time, after BearSSL's
// `ghash_ctmul64`: carry-less multiplication done with integer
// multiplications whose operands have every fourth bit set, so carries
// land in the holes and are masked off.
//
// Differences from Rust:
// - `Ghash::new` is `init(h:)`; `update` takes `y` as `inout InlineArray<16, UInt8>`
//   and the data as a `Span`.
// - `Ghash` is `~Copyable` (Rust's is `Clone`, which nothing calls, and its `Drop` clears
//   the key). Swift 6.4 cannot write in `deinit` (see Crypto.swift): `zeroize()` clears
//   it on request.
// - The hand-written `Debug` is dropped (see Crypto.swift).
// - `reverse_bits` is `reverseBits64` (Bytes.swift), a branch-free swap network.

/// The low 64 bits of the carry-less product of `x` and `y`.
private func bmul64(_ x: UInt64, _ y: UInt64) -> UInt64 {
    let m0: UInt64 = 0x1111_1111_1111_1111
    let m1: UInt64 = m0 << 1
    let m2: UInt64 = m0 << 2
    let m3: UInt64 = m0 << 3
    let x0 = x & m0, x1 = x & m1, x2 = x & m2, x3 = x & m3
    let y0 = y & m0, y1 = y & m1, y2 = y & m2, y3 = y & m3
    let z0 = (x0 &* y0) ^ (x1 &* y3) ^ (x2 &* y2) ^ (x3 &* y1)
    let z1 = (x0 &* y1) ^ (x1 &* y0) ^ (x2 &* y3) ^ (x3 &* y2)
    let z2 = (x0 &* y2) ^ (x1 &* y1) ^ (x2 &* y0) ^ (x3 &* y3)
    let z3 = (x0 &* y3) ^ (x1 &* y2) ^ (x2 &* y1) ^ (x3 &* y0)
    return (z0 & m0) | (z1 & m1) | (z2 & m2) | (z3 & m3)
}

/// The hash key H, with its bit-reversed halves.
///
/// A value dropped without `zeroize()` is not cleared, unlike Rust's `Drop`.
public struct Ghash: ~Copyable {
    var h0: UInt64
    var h1: UInt64
    var h0r: UInt64
    var h1r: UInt64

    /// The hash with key `h` (the block cipher's encryption of zero).
    public init(h: borrowing InlineArray<16, UInt8>) {
        let s = h.span
        h1 = loadBE64(s, 0)
        h0 = loadBE64(s, 8)
        h0r = reverseBits64(h0)
        h1r = reverseBits64(h1)
    }

    /// Folds `data` into `y`, zero-padding a partial last block.
    public func update(_ y: inout InlineArray<16, UInt8>, _ data: Span<UInt8>) {
        var y1 = loadBE64(y.span, 0)
        var y0 = loadBE64(y.span, 8)
        var off = 0
        while off + 16 <= data.count {
            y1 ^= loadBE64(data, off)
            y0 ^= loadBE64(data, off + 8)
            (y1, y0) = mul(y1, y0)
            off += 16
        }
        if off < data.count {
            var last = InlineArray<16, UInt8>(repeating: 0)
            var i = 0
            while off + i < data.count {
                last[i] = data[off + i]
                i += 1
            }
            y1 ^= loadBE64(last.span, 0)
            y0 ^= loadBE64(last.span, 8)
            (y1, y0) = mul(y1, y0)
        }
        storeBE64(&y, 0, y1)
        storeBE64(&y, 8, y0)
    }

    /// `(y1, y0)` times H.
    private func mul(_ y1: UInt64, _ y0: UInt64) -> (UInt64, UInt64) {
        let h2 = h0 ^ h1
        let h2r = h0r ^ h1r
        let y0r = reverseBits64(y0)
        let y1r = reverseBits64(y1)
        let y2 = y0 ^ y1
        let y2r = y0r ^ y1r
        // Karatsuba: the low halves of the products directly, the high
        // halves from the bit-reversed operands.
        let z0 = bmul64(y0, h0)
        let z1 = bmul64(y1, h1)
        var z2 = bmul64(y2, h2)
        var z0h = bmul64(y0r, h0r)
        var z1h = bmul64(y1r, h1r)
        var z2h = bmul64(y2r, h2r)
        z2 ^= z0 ^ z1
        z2h ^= z0h ^ z1h
        z0h = reverseBits64(z0h) >> 1
        z1h = reverseBits64(z1h) >> 1
        z2h = reverseBits64(z2h) >> 1
        var v0 = z0
        var v1 = z0h ^ z2
        var v2 = z1 ^ z2h
        var v3 = z1h
        // The product of the bit-reflected values is one bit short.
        v3 = (v3 << 1) | (v2 >> 63)
        v2 = (v2 << 1) | (v1 >> 63)
        v1 = (v1 << 1) | (v0 >> 63)
        v0 <<= 1
        // Reduce modulo x^128 + x^7 + x^2 + x + 1, reflected.
        v2 ^= v0 ^ (v0 >> 1) ^ (v0 >> 2) ^ (v0 >> 7)
        v1 ^= (v0 << 63) ^ (v0 << 62) ^ (v0 << 57)
        v3 ^= v1 ^ (v1 >> 1) ^ (v1 >> 2) ^ (v1 >> 7)
        v2 ^= (v1 << 63) ^ (v1 << 62) ^ (v1 << 57)
        return (v3, v2)
    }

    /// Clears the key (what Rust's `Drop` does).
    public mutating func zeroize() {
        wipe(&h0, to: 0)
        wipe(&h1, to: 0)
        wipe(&h0r, to: 0)
        wipe(&h1r, to: 0)
    }
}
