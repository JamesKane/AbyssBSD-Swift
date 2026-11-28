// SPDX-License-Identifier: BSD-2-Clause
// Port of AbyssBSD-Rust lib/crypto/src/blake2b.rs (9a63d8e).
//
// BLAKE2b (RFC 7693), unkeyed, with any digest length up to 64 bytes.
//
// Differences from Rust:
// - `Blake2b::new(out)` is `init(out:)`; Rust's `assert!` on the length is
//   `precondition` with the same message (a broken invariant, not untrusted input), as is
//   `finish`'s check on the output length. `finish(into:)` takes the output as a `MutableSpan`.
// - `SIGMA: [[usize; 16]; 12]` is one flat `InlineArray<192, UInt8>` (row `r`, column `i`
//   at `16 * r + i`); the counter `t` is a `UInt128` advanced with `&+` (it cannot wrap).
// - The derived-by-hand `Debug` is dropped (see Crypto.swift).

private let blake2bIV: InlineArray<8, UInt64> = [
    0x6a09_e667_f3bc_c908, 0xbb67_ae85_84ca_a73b, 0x3c6e_f372_fe94_f82b, 0xa54f_f53a_5f1d_36f1,
    0x510e_527f_ade6_82d1, 0x9b05_688c_2b3e_6c1f, 0x1f83_d9ab_fb41_bd6b, 0x5be0_cd19_137e_2179,
]

private let blake2bSigma: InlineArray<192, UInt8> = [
    0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
    14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3,
    11, 8, 12, 0, 5, 2, 15, 13, 10, 14, 3, 6, 7, 1, 9, 4,
    7, 9, 3, 1, 13, 12, 11, 14, 2, 6, 5, 10, 4, 0, 15, 8,
    9, 0, 5, 7, 2, 4, 10, 15, 14, 1, 11, 12, 6, 8, 3, 13,
    2, 12, 6, 10, 0, 11, 8, 3, 4, 13, 7, 5, 15, 14, 1, 9,
    12, 5, 1, 15, 14, 13, 4, 10, 0, 7, 6, 3, 9, 2, 8, 11,
    13, 11, 7, 14, 12, 1, 3, 9, 5, 0, 15, 4, 8, 6, 2, 10,
    6, 15, 14, 9, 11, 3, 0, 8, 12, 2, 13, 7, 1, 4, 10, 5,
    10, 2, 8, 4, 7, 6, 1, 5, 15, 11, 9, 14, 3, 12, 13, 0,
    0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
    14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3,
]

/// Bytes per input block.
private let blake2bBlock = 128

private func g(
    _ v: inout InlineArray<16, UInt64>, _ a: Int, _ b: Int, _ c: Int, _ d: Int,
    _ x: UInt64, _ y: UInt64
) {
    v[a] = v[a] &+ v[b] &+ x
    v[d] = rotr64(v[d] ^ v[a], 32)
    v[c] = v[c] &+ v[d]
    v[b] = rotr64(v[b] ^ v[c], 24)
    v[a] = v[a] &+ v[b] &+ y
    v[d] = rotr64(v[d] ^ v[a], 16)
    v[c] = v[c] &+ v[d]
    v[b] = rotr64(v[b] ^ v[c], 63)
}

/// An incremental BLAKE2b hash.
public struct Blake2b: Sendable {
    /// The longest digest.
    public static let maxOut = 64

    var h: InlineArray<8, UInt64>
    var t: UInt128
    var buf: InlineArray<128, UInt8>
    var len: Int
    var out: Int

    /// A hash producing `out` bytes (1 to 64).
    ///
    /// Traps if `out` is 0 or above 64.
    public init(out: Int) {
        precondition(out >= 1 && out <= Blake2b.maxOut, "BLAKE2b digest length")
        var h = blake2bIV
        // Parameter block: digest length, no key, fanout 1, depth 1.
        h[0] ^= 0x0101_0000 ^ UInt64(out)
        self.h = h
        t = 0
        buf = InlineArray(repeating: 0)
        len = 0
        self.out = out
    }

    private mutating func compress(last: Bool) {
        var m = InlineArray<16, UInt64>(repeating: 0)
        var i = 0
        while i < 16 {
            m[i] = loadLE64(buf.span, 8 * i)
            i += 1
        }
        var v = InlineArray<16, UInt64>(repeating: 0)
        i = 0
        while i < 8 {
            v[i] = h[i]
            v[i + 8] = blake2bIV[i]
            i += 1
        }
        v[12] ^= UInt64(truncatingIfNeeded: t)
        v[13] ^= UInt64(truncatingIfNeeded: t >> 64)
        if last {
            v[14] = ~v[14]
        }
        var r = 0
        while r < 12 {
            let s = 16 * r
            @inline(__always) func w(_ k: Int) -> UInt64 { m[Int(blake2bSigma[s + k])] }
            g(&v, 0, 4, 8, 12, w(0), w(1))
            g(&v, 1, 5, 9, 13, w(2), w(3))
            g(&v, 2, 6, 10, 14, w(4), w(5))
            g(&v, 3, 7, 11, 15, w(6), w(7))
            g(&v, 0, 5, 10, 15, w(8), w(9))
            g(&v, 1, 6, 11, 12, w(10), w(11))
            g(&v, 2, 7, 8, 13, w(12), w(13))
            g(&v, 3, 4, 9, 14, w(14), w(15))
            r += 1
        }
        i = 0
        while i < 8 {
            h[i] ^= v[i] ^ v[i + 8]
            i += 1
        }
    }

    /// Absorbs `data`.
    public mutating func update(_ data: Span<UInt8>) {
        var pos = 0
        while pos < data.count {
            // The last block is compressed in `finish`, so a full buffer
            // is compressed only when more input follows.
            if len == blake2bBlock {
                t = t &+ UInt128(blake2bBlock)
                compress(last: false)
                len = 0
            }
            let n = min(blake2bBlock - len, data.count - pos)
            var i = 0
            while i < n {
                buf[len + i] = data[pos + i]
                i += 1
            }
            len += n
            pos += n
        }
    }

    /// The digest, into `out` (the length given to `init(out:)`).
    ///
    /// Traps if `out` is not the digest length.
    public consuming func finish(into out: inout MutableSpan<UInt8>) {
        precondition(out.count == self.out, "BLAKE2b digest length")
        t = t &+ UInt128(len)
        var i = len
        while i < blake2bBlock {
            buf[i] = 0
            i += 1
        }
        compress(last: true)
        var full = InlineArray<64, UInt8>(repeating: 0)
        i = 0
        while i < 8 {
            storeLE64(&full, 8 * i, h[i])
            i += 1
        }
        i = 0
        while i < self.out {
            out[i] = full[i]
            i += 1
        }
        wipe(&full, to: InlineArray(repeating: 0))
        wipe(&h, to: InlineArray(repeating: 0))
        wipe(&buf, to: InlineArray(repeating: 0))
    }
}
