// SPDX-License-Identifier: BSD-2-Clause
// Port of AbyssBSD-Rust lib/crypto/src/chacha20.rs (9a63d8e).
//
// ChaCha20 (RFC 8439 §2.3), with the original layout's 128-bit block
// counter in the last four state words (FreeBSD's fxrng treats the
// counter and nonce as one 128-bit counter, which never wraps in
// practice).
//
// Differences from Rust:
// - The module is the caseless enum `ChaCha20`: `chacha20::block` is
//   `ChaCha20.block(key:counter:)`, `chacha20::BLOCK` is `ChaCha20.blockSize` and
//   `chacha20::Stream` is `ChaCha20.Stream`.
// - `Stream` is `~Copyable` (Rust's is `Clone`, which nothing in the baseline calls, and its
//   `Drop` clears the key). Swift 6.4 cannot write in `deinit` (see Crypto.swift), so
//   `zeroize()` clears the key on request. `Stream::new` is `init(key:counter:)` and is
//   not `const`.
// - The hand-written `Debug` is dropped (see Crypto.swift).

/// ChaCha20's block function and keystream.
public enum ChaCha20 {
    /// "expand 32-byte k".
    private static let sigma: InlineArray<4, UInt32> = [
        0x6170_7865, 0x3320_646e, 0x7962_2d32, 0x6b20_6574,
    ]

    /// Bytes per block.
    public static let blockSize = 64

    private static func quarter(
        _ s: inout InlineArray<16, UInt32>, _ a: Int, _ b: Int, _ c: Int, _ d: Int
    ) {
        s[a] = s[a] &+ s[b]
        s[d] = rotl32(s[d] ^ s[a], 16)
        s[c] = s[c] &+ s[d]
        s[b] = rotl32(s[b] ^ s[c], 12)
        s[a] = s[a] &+ s[b]
        s[d] = rotl32(s[d] ^ s[a], 8)
        s[c] = s[c] &+ s[d]
        s[b] = rotl32(s[b] ^ s[c], 7)
    }

    /// The block function: 64 bytes of keystream for `key` at `counter`.
    public static func block(
        key: borrowing InlineArray<32, UInt8>, counter: UInt128
    ) -> InlineArray<64, UInt8> {
        var initial = InlineArray<16, UInt32>(repeating: 0)
        var i = 0
        while i < 4 {
            initial[i] = sigma[i]
            i += 1
        }
        i = 0
        while i < 8 {
            initial[4 + i] = loadLE32(key.span, 4 * i)
            i += 1
        }
        // Constant shifts only: a variable 128-bit shift calls `__lshrti3`, which no
        // Embedded image supplies.
        initial[12] = UInt32(truncatingIfNeeded: counter)
        initial[13] = UInt32(truncatingIfNeeded: counter >> 32)
        initial[14] = UInt32(truncatingIfNeeded: counter >> 64)
        initial[15] = UInt32(truncatingIfNeeded: counter >> 96)
        var s = initial
        var round = 0
        while round < 10 {
            quarter(&s, 0, 4, 8, 12)
            quarter(&s, 1, 5, 9, 13)
            quarter(&s, 2, 6, 10, 14)
            quarter(&s, 3, 7, 11, 15)
            quarter(&s, 0, 5, 10, 15)
            quarter(&s, 1, 6, 11, 12)
            quarter(&s, 2, 7, 8, 13)
            quarter(&s, 3, 4, 9, 14)
            round += 1
        }
        var out = InlineArray<64, UInt8>(repeating: 0)
        i = 0
        while i < 16 {
            storeLE32(&out, 4 * i, s[i] &+ initial[i])
            i += 1
        }
        return out
    }

    /// A keystream: `key` from block `counter` on.
    ///
    /// A value dropped without `zeroize()` is not cleared, unlike Rust's `Drop`.
    public struct Stream: ~Copyable {
        var key: InlineArray<32, UInt8>
        var counter: UInt128

        /// The keystream of `key` from block `counter`.
        public init(key: InlineArray<32, UInt8>, counter: UInt128) {
            self.key = key
            self.counter = counter
        }

        /// Fills `out` with the next keystream bytes, whole blocks at a time
        /// (a partial last block's rest is discarded).
        public mutating func fill(_ out: inout MutableSpan<UInt8>) {
            var pos = 0
            while pos < out.count {
                let b = ChaCha20.block(key: key, counter: counter)
                let n = min(blockSize, out.count - pos)
                var i = 0
                while i < n {
                    out[pos + i] = b[i]
                    i += 1
                }
                counter = counter &+ 1
                pos += n
            }
        }

        /// Replaces the key, keeping the counter (as fxrng's rekeying does).
        public mutating func rekey(_ key: InlineArray<32, UInt8>) {
            self.key = key
        }

        /// Clears the key (what Rust's `Drop` does).
        public mutating func zeroize() {
            wipe(&key, to: InlineArray(repeating: 0))
        }
    }
}
