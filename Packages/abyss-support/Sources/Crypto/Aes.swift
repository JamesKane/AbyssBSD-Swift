// SPDX-License-Identifier: BSD-2-Clause
// Port of AbyssBSD-Rust lib/crypto/src/aes.rs (9a63d8e).
//
// AES (FIPS 197) with 128-, 192-, and 256-bit keys, in constant time.
//
// The S-box is computed, not looked up: the inverse in GF(2^8) as
// x^254, eight bytes at a time in a `UInt64`, then the affine map. There are
// no data-dependent branches or memory accesses. It is slow (the CPU's
// instructions are the fast path, `sys/crypto`); the key schedule here
// also feeds those instructions.
//
// Differences from Rust:
// - `Aes::new` is the failable `init?(key:)`. `round_keys` is the `roundKeys` property,
//   a `Span` borrowed from the value; `dec_round_keys` returns an `InlineArray<240, UInt8>`.
// - The Rust `const fn`s are plain functions (nothing evaluates them at compile time).
//   `sub_state` takes a non-escaping function in place of `fn(u64) -> u64`.
// - `Aes` is `~Copyable` (Rust's `Aes` is `Clone`, and `Drop` clears the round keys). Swift
//   6.4 has no way to write in `deinit` (see Crypto.swift), so the round keys are not
//   cleared at drop; `zeroize()` clears them on request. The key schedule's temporary
//   words are cleared through `wipe`, as Rust's `w.fill(0)`.
// - The derived-by-hand `Debug` is dropped (see Crypto.swift).

/// Bytes per block.
public let aesBlock = 16

private let lo: UInt64 = 0x0101_0101_0101_0101

/// Multiplies each byte by x.
private func xtime(_ x: UInt64) -> UInt64 {
    ((x & 0x7f7f_7f7f_7f7f_7f7f) << 1) ^ (((x >> 7) & lo) &* 0x1b)
}

/// Multiplies each byte of `a` by the matching byte of `b`.
private func gmul(_ a: UInt64, _ b: UInt64) -> UInt64 {
    var a = a
    var r: UInt64 = 0
    var i: UInt64 = 0
    while i < 8 {
        r ^= a & (((b >> i) & lo) &* 0xff)
        a = xtime(a)
        i += 1
    }
    return r
}

/// Each byte's inverse (0 stays 0): x^254 = x^2 x^4 ... x^128.
private func inverse(_ x: UInt64) -> UInt64 {
    var t = gmul(x, x)
    var r = t
    var i = 0
    while i < 6 {
        t = gmul(t, t)
        r = gmul(r, t)
        i += 1
    }
    return r
}

/// Rotates each byte left by `k` (1 to 7).
private func byteRotl(_ x: UInt64, _ k: UInt64) -> UInt64 {
    let hi = ((0xff << k) & 0xff) &* lo
    return ((x << k) & hi) | ((x >> (8 - k)) & ~hi)
}

/// SubBytes on eight bytes.
private func sub(_ x: UInt64) -> UInt64 {
    let b = inverse(x)
    return b ^ byteRotl(b, 1) ^ byteRotl(b, 2) ^ byteRotl(b, 3) ^ byteRotl(b, 4) ^ (0x63 &* lo)
}

/// InvSubBytes on eight bytes.
private func invSub(_ x: UInt64) -> UInt64 {
    inverse(byteRotl(x, 1) ^ byteRotl(x, 3) ^ byteRotl(x, 6) ^ (0x05 &* lo))
}

private func subState(_ s: inout InlineArray<16, UInt8>, _ f: (UInt64) -> UInt64) {
    var half = 0
    while half < 2 {
        let v = f(loadLE64(s.span, 8 * half))
        storeLE64(&s, 8 * half, v)
        half += 1
    }
}

private func subWord(_ w: UInt32) -> UInt32 {
    UInt32(truncatingIfNeeded: sub(UInt64(w)))
}

/// Multiplies a byte by x.
private func xt(_ b: UInt8) -> UInt8 {
    (b << 1) ^ ((b >> 7) &* 0x1b)
}

/// Multiplies a byte by a constant.
private func mulc(_ b: UInt8, _ c: UInt8) -> UInt8 {
    UInt8(truncatingIfNeeded: gmul(UInt64(b), UInt64(c)))
}

private func mixColumn(_ s: inout InlineArray<16, UInt8>, _ o: Int) {
    let a0 = s[o], a1 = s[o + 1], a2 = s[o + 2], a3 = s[o + 3]
    let all = a0 ^ a1 ^ a2 ^ a3
    s[o] ^= all ^ xt(a0 ^ a1)
    s[o + 1] ^= all ^ xt(a1 ^ a2)
    s[o + 2] ^= all ^ xt(a2 ^ a3)
    s[o + 3] ^= all ^ xt(a3 ^ a0)
}

private func invMixColumn<let N: Int>(_ c: inout InlineArray<N, UInt8>, _ o: Int) {
    let a0 = c[o], a1 = c[o + 1], a2 = c[o + 2], a3 = c[o + 3]
    c[o] = mulc(a0, 14) ^ mulc(a1, 11) ^ mulc(a2, 13) ^ mulc(a3, 9)
    c[o + 1] = mulc(a0, 9) ^ mulc(a1, 14) ^ mulc(a2, 11) ^ mulc(a3, 13)
    c[o + 2] = mulc(a0, 13) ^ mulc(a1, 9) ^ mulc(a2, 14) ^ mulc(a3, 11)
    c[o + 3] = mulc(a0, 11) ^ mulc(a1, 13) ^ mulc(a2, 9) ^ mulc(a3, 14)
}

private func shiftRows(_ s: inout InlineArray<16, UInt8>) {
    let t = s
    var c = 0
    while c < 4 {
        var r = 1
        while r < 4 {
            s[4 * c + r] = t[4 * ((c + r) % 4) + r]
            r += 1
        }
        c += 1
    }
}

private func invShiftRows(_ s: inout InlineArray<16, UInt8>) {
    let t = s
    var c = 0
    while c < 4 {
        var r = 1
        while r < 4 {
            s[4 * ((c + r) % 4) + r] = t[4 * c + r]
            r += 1
        }
        c += 1
    }
}

/// An expanded key.
///
/// A value dropped without `zeroize()` is not cleared, unlike Rust's `Drop`.
public struct Aes: ~Copyable {
    var nRounds: Int
    /// Round keys, 16 bytes each, in the order encryption uses them.
    var rk: InlineArray<240, UInt8>

    /// Expands a 16-, 24-, or 32-byte key; `nil` for another length.
    public init?(key: Span<UInt8>) {
        let nk: Int
        switch key.count {
        case 16, 24, 32: nk = key.count / 4
        default: return nil
        }
        let rounds = nk + 6
        var w = InlineArray<60, UInt32>(repeating: 0)
        var j = 0
        while j < nk {
            w[j] = loadBE32(key, 4 * j)
            j += 1
        }
        var rcon: UInt8 = 1
        var i = nk
        while i < 4 * (rounds + 1) {
            var t = w[i - 1]
            if i % nk == 0 {
                t = subWord(rotl32(t, 8)) ^ (UInt32(rcon) << 24)
                rcon = xt(rcon)
            } else if nk > 6 && i % nk == 4 {
                t = subWord(t)
            }
            w[i] = w[i - nk] ^ t
            i += 1
        }
        var rk = InlineArray<240, UInt8>(repeating: 0)
        i = 0
        while i < 60 {
            storeBE32(&rk, 4 * i, w[i])
            i += 1
        }
        wipe(&w, to: InlineArray(repeating: 0))
        self.nRounds = rounds
        self.rk = rk
    }

    /// 10, 12, or 14.
    public var rounds: Int { nRounds }

    /// The encryption round keys, `16 * (rounds + 1)` bytes.
    public var roundKeys: Span<UInt8> {
        @_lifetime(borrow self)
        borrowing get { rk.span.extracting(0..<16 * (nRounds + 1)) }
    }

    /// The equivalent inverse cipher's round keys (FIPS 197 §5.3.5), as
    /// AESDEC and AESD use them: the encryption keys reversed, with
    /// InvMixColumns applied to all but the first and last.
    public func decRoundKeys() -> InlineArray<240, UInt8> {
        let n = nRounds
        var dk = InlineArray<240, UInt8>(repeating: 0)
        var i = 0
        while i <= n {
            var b = 0
            while b < 16 {
                dk[16 * i + b] = rk[16 * (n - i) + b]
                b += 1
            }
            if i != 0 && i != n {
                var c = 0
                while c < 4 {
                    invMixColumn(&dk, 16 * i + 4 * c)
                    c += 1
                }
            }
            i += 1
        }
        return dk
    }

    private func addRoundKey(_ s: inout InlineArray<16, UInt8>, _ o: Int) {
        var i = 0
        while i < 16 {
            s[i] ^= rk[o + i]
            i += 1
        }
    }

    public func encryptBlock(_ s: inout InlineArray<16, UInt8>) {
        addRoundKey(&s, 0)
        var r = 1
        while r <= nRounds {
            subState(&s, sub)
            shiftRows(&s)
            if r != nRounds {
                var c = 0
                while c < 4 {
                    mixColumn(&s, 4 * c)
                    c += 1
                }
            }
            addRoundKey(&s, 16 * r)
            r += 1
        }
    }

    public func decryptBlock(_ s: inout InlineArray<16, UInt8>) {
        addRoundKey(&s, 16 * nRounds)
        var r = nRounds - 1
        while r >= 0 {
            invShiftRows(&s)
            subState(&s, invSub)
            addRoundKey(&s, 16 * r)
            if r != 0 {
                var c = 0
                while c < 4 {
                    invMixColumn(&s, 4 * c)
                    c += 1
                }
            }
            r -= 1
        }
    }

    /// Clears the round keys (what Rust's `Drop` does).
    public mutating func zeroize() {
        wipe(&rk, to: InlineArray(repeating: 0))
    }
}
