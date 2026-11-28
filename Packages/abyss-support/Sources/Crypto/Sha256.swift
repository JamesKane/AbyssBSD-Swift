// SPDX-License-Identifier: BSD-2-Clause
// Port of AbyssBSD-Rust lib/crypto/src/sha256.rs (9a63d8e).
//
// SHA-256 (FIPS 180-4 §6.2).
//
// Differences from Rust:
// - `new()` is `init()`; `sha256::digest` is `Sha256.digest(_:)`; the `Hash` impl is a
//   conformance whose `finish(into:)` copies the digest out.
// - The derived `Debug` is dropped (see Crypto.swift).
// - `K` is a flat `InlineArray` literal.

/// A SHA-256 computation in progress.
public struct Sha256: Hash, Sendable {
    var h: InlineArray<8, UInt32>
    var block: InlineArray<64, UInt8>
    var fill: Int
    var len: UInt64

    public static var blockLength: Int { 64 }
    public static var digestLength: Int { 32 }

    public init() {
        h = [
            0x6a09_e667, 0xbb67_ae85, 0x3c6e_f372, 0xa54f_f53a,
            0x510e_527f, 0x9b05_688c, 0x1f83_d9ab, 0x5be0_cd19,
        ]
        block = InlineArray(repeating: 0)
        fill = 0
        len = 0
    }

    public mutating func update(_ data: Span<UInt8>) {
        len = len &+ UInt64(data.count)
        var pos = 0
        if fill != 0 {
            let n = min(64 - fill, data.count)
            var i = 0
            while i < n {
                block[fill + i] = data[i]
                i += 1
            }
            fill += n
            pos = n
            if fill < 64 { return }
            let b = block
            compress(b.span, 0)
            fill = 0
        }
        while pos + 64 <= data.count {
            compress(data, pos)
            pos += 64
        }
        let rest = data.count - pos
        var i = 0
        while i < rest {
            block[i] = data[pos + i]
            i += 1
        }
        fill = rest
    }

    public consuming func finish() -> InlineArray<32, UInt8> {
        let bits = len &* 8
        let pad = InlineArray<64, UInt8>(repeating: 0)
        let one: InlineArray<1, UInt8> = [0x80]
        update(one.span)
        if fill > 56 {
            update(pad.span.extracting(0..<64 - fill))
        }
        update(pad.span.extracting(0..<56 - fill))
        var tail = InlineArray<8, UInt8>(repeating: 0)
        storeBE64(&tail, 0, bits)
        update(tail.span)
        var out = InlineArray<32, UInt8>(repeating: 0)
        var i = 0
        while i < 8 {
            storeBE32(&out, 4 * i, h[i])
            i += 1
        }
        return out
    }

    public consuming func finish(into out: inout MutableSpan<UInt8>) {
        let d = finish()
        var i = 0
        while i < 32 {
            out[i] = d[i]
            i += 1
        }
    }

    private mutating func compress(_ b: Span<UInt8>, _ o: Int) {
        var w = InlineArray<64, UInt32>(repeating: 0)
        var i = 0
        while i < 16 {
            w[i] = loadBE32(b, o + 4 * i)
            i += 1
        }
        i = 16
        while i < 64 {
            let x = w[i - 15]
            let y = w[i - 2]
            let s0 = rotr32(x, 7) ^ rotr32(x, 18) ^ (x >> 3)
            let s1 = rotr32(y, 17) ^ rotr32(y, 19) ^ (y >> 10)
            w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            i += 1
        }
        var a = h[0], bb = h[1], c = h[2], d = h[3]
        var e = h[4], f = h[5], g = h[6], hh = h[7]
        i = 0
        while i < 64 {
            let s1 = rotr32(e, 6) ^ rotr32(e, 11) ^ rotr32(e, 25)
            let ch = (e & f) ^ (~e & g)
            let t1 = hh &+ s1 &+ ch &+ sha256K[i] &+ w[i]
            let s0 = rotr32(a, 2) ^ rotr32(a, 13) ^ rotr32(a, 22)
            let maj = (a & bb) ^ (a & c) ^ (bb & c)
            let t2 = s0 &+ maj
            hh = g
            g = f
            f = e
            e = d &+ t1
            d = c
            c = bb
            bb = a
            a = t1 &+ t2
            i += 1
        }
        h[0] = h[0] &+ a
        h[1] = h[1] &+ bb
        h[2] = h[2] &+ c
        h[3] = h[3] &+ d
        h[4] = h[4] &+ e
        h[5] = h[5] &+ f
        h[6] = h[6] &+ g
        h[7] = h[7] &+ hh
    }

    /// The SHA-256 digest of `data`.
    public static func digest(_ data: Span<UInt8>) -> InlineArray<32, UInt8> {
        var s = Sha256()
        s.update(data)
        return s.finish()
    }
}

let sha256K: InlineArray<64, UInt32> = [
    0x428a_2f98, 0x7137_4491, 0xb5c0_fbcf, 0xe9b5_dba5, 0x3956_c25b, 0x59f1_11f1, 0x923f_82a4, 0xab1c_5ed5,
    0xd807_aa98, 0x1283_5b01, 0x2431_85be, 0x550c_7dc3, 0x72be_5d74, 0x80de_b1fe, 0x9bdc_06a7, 0xc19b_f174,
    0xe49b_69c1, 0xefbe_4786, 0x0fc1_9dc6, 0x240c_a1cc, 0x2de9_2c6f, 0x4a74_84aa, 0x5cb0_a9dc, 0x76f9_88da,
    0x983e_5152, 0xa831_c66d, 0xb003_27c8, 0xbf59_7fc7, 0xc6e0_0bf3, 0xd5a7_9147, 0x06ca_6351, 0x1429_2967,
    0x27b7_0a85, 0x2e1b_2138, 0x4d2c_6dfc, 0x5338_0d13, 0x650a_7354, 0x766a_0abb, 0x81c2_c92e, 0x9272_2c85,
    0xa2bf_e8a1, 0xa81a_664b, 0xc24b_8b70, 0xc76c_51a3, 0xd192_e819, 0xd699_0624, 0xf40e_3585, 0x106a_a070,
    0x19a4_c116, 0x1e37_6c08, 0x2748_774c, 0x34b0_bcb5, 0x391c_0cb3, 0x4ed8_aa4a, 0x5b9c_ca4f, 0x682e_6ff3,
    0x748f_82ee, 0x78a5_636f, 0x84c8_7814, 0x8cc7_0208, 0x90be_fffa, 0xa450_6ceb, 0xbef9_a3f7, 0xc671_78f2,
]
