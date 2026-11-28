// SPDX-License-Identifier: BSD-2-Clause
// Port of AbyssBSD-Rust lib/crypto/src/sha1.rs (9a63d8e).
//
// SHA-1 (FIPS 180-4 §6.1), for the identifiers FreeBSD derives with it
// (`ether_gen_addr_byname`'s link-layer addresses), and for HMAC-SHA1 in
// TLS 1.0–1.2's CBC suites.
//
// Differences from Rust:
// - `Sha1::new()` is `init()`, and the `Hash` impl is a conformance whose
//   `finish(into:)` copies the digest out. `sha1::digest` is `Sha1.digest(_:)`.
// - The derived `Debug` is dropped (see Crypto.swift).

/// A SHA-1 computation in progress.
public struct Sha1: Hash, Sendable {
    var h: InlineArray<5, UInt32>
    var block: InlineArray<64, UInt8>
    var fill: Int
    var len: UInt64

    public static var blockLength: Int { 64 }
    public static var digestLength: Int { 20 }

    public init() {
        h = [0x6745_2301, 0xefcd_ab89, 0x98ba_dcfe, 0x1032_5476, 0xc3d2_e1f0]
        block = InlineArray(repeating: 0)
        fill = 0
        len = 0
    }

    public mutating func update(_ data: Span<UInt8>) {
        len = len &+ UInt64(data.count)
        var pos = 0
        while pos < data.count {
            let n = min(64 - fill, data.count - pos)
            var i = 0
            while i < n {
                block[fill + i] = data[pos + i]
                i += 1
            }
            fill += n
            pos += n
            if fill == 64 {
                let b = block
                compress(b.span)
                fill = 0
            }
        }
    }

    public consuming func finish() -> InlineArray<20, UInt8> {
        let bits = len &* 8
        let one: InlineArray<1, UInt8> = [0x80]
        update(one.span)
        let zero: InlineArray<1, UInt8> = [0]
        while fill != 56 {
            update(zero.span)
        }
        var tail = InlineArray<8, UInt8>(repeating: 0)
        storeBE64(&tail, 0, bits)
        update(tail.span)
        var out = InlineArray<20, UInt8>(repeating: 0)
        var i = 0
        while i < 5 {
            storeBE32(&out, 4 * i, h[i])
            i += 1
        }
        return out
    }

    public consuming func finish(into out: inout MutableSpan<UInt8>) {
        let d = finish()
        var i = 0
        while i < 20 {
            out[i] = d[i]
            i += 1
        }
    }

    private mutating func compress(_ b: Span<UInt8>) {
        var w = InlineArray<80, UInt32>(repeating: 0)
        var i = 0
        while i < 16 {
            w[i] = loadBE32(b, 4 * i)
            i += 1
        }
        i = 16
        while i < 80 {
            w[i] = rotl32(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1)
            i += 1
        }
        var a = h[0], bb = h[1], c = h[2], d = h[3], e = h[4]
        i = 0
        while i < 80 {
            let f: UInt32
            let k: UInt32
            switch i {
            case 0...19: (f, k) = ((bb & c) | (~bb & d), 0x5a82_7999)
            case 20...39: (f, k) = (bb ^ c ^ d, 0x6ed9_eba1)
            case 40...59: (f, k) = ((bb & c) | (bb & d) | (c & d), 0x8f1b_bcdc)
            default: (f, k) = (bb ^ c ^ d, 0xca62_c1d6)
            }
            let t = rotl32(a, 5) &+ f &+ e &+ k &+ w[i]
            e = d
            d = c
            c = rotl32(bb, 30)
            bb = a
            a = t
            i += 1
        }
        h[0] = h[0] &+ a
        h[1] = h[1] &+ bb
        h[2] = h[2] &+ c
        h[3] = h[3] &+ d
        h[4] = h[4] &+ e
    }

    /// The SHA-1 digest of `data`.
    public static func digest(_ data: Span<UInt8>) -> InlineArray<20, UInt8> {
        var s = Sha1()
        s.update(data)
        return s.finish()
    }
}
