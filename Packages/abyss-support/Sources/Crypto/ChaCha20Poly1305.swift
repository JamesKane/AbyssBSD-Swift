// SPDX-License-Identifier: BSD-2-Clause
// Port of AbyssBSD-Rust lib/crypto/src/chacha20poly1305.rs (9a63d8e).
//
// ChaCha20-Poly1305 (RFC 8439 §2.8), with `Stream` taking the text in
// pieces of any length.
//
// Differences from Rust:
// - The module is the caseless enum `ChaCha20Poly1305`; `TAG` and `NONCE` are
//   `tagLength` and `nonceLength`, and `seal` and `open` are static functions.
// - `Stream` is `~Copyable`, as in Rust, which clears `key` and `ks` in `Drop`. Swift 6.4
//   cannot write in `deinit` (see Crypto.swift): `finish` (mutating) clears them, and `zeroize()`
//   does so on request. `finish` is `mutating` and calls the MAC's `finish` directly (Rust clones the field because
//   a `Drop` type cannot be moved out of; a mutating `finish` needs no copy).
// - The hand-written `Debug` is dropped (see Crypto.swift). `seal` and `open` take the
//   text as `inout MutableSpan<UInt8>`; `open` returns `false` and leaves `data`
//   untouched if the tag is wrong.

/// ChaCha20-Poly1305 AEAD.
public enum ChaCha20Poly1305 {
    /// Bytes in a tag.
    public static let tagLength = 16
    /// Bytes in a nonce.
    public static let nonceLength = 12

    /// The 128-bit block counter for `nonce` at block `n`.
    private static func counter(_ nonce: borrowing InlineArray<12, UInt8>, _ n: UInt32) -> UInt128 {
        var b = InlineArray<16, UInt8>(repeating: 0)
        storeLE32(&b, 0, n)
        var i = 0
        while i < 12 {
            b[4 + i] = nonce[i]
            i += 1
        }
        return UInt128(loadLE64(b.span, 8)) << 64 | UInt128(loadLE64(b.span, 0))
    }

    /// An encryption or decryption in progress.
    ///
    /// A value dropped without `zeroize()` is not cleared, unlike Rust's `Drop`.
    public struct Stream: ~Copyable {
        var key: InlineArray<32, UInt8>
        var ctr: UInt128
        var ks: InlineArray<64, UInt8>
        var used: Int
        var mac: Poly1305
        var aad: UInt64
        var len: UInt64

        /// Starts with `key`, `nonce`, and the additional data `aad`.
        public init(
            key: borrowing InlineArray<32, UInt8>, nonce: borrowing InlineArray<12, UInt8>,
            aad: Span<UInt8>
        ) {
            var k0 = ChaCha20.block(key: key, counter: ChaCha20Poly1305.counter(nonce, 0))
            var mk = InlineArray<32, UInt8>(repeating: 0)
            var i = 0
            while i < 32 {
                mk[i] = k0[i]
                i += 1
            }
            var mac = Poly1305(key: mk)
            wipe(&k0, to: InlineArray(repeating: 0))
            wipe(&mk, to: InlineArray(repeating: 0))
            mac.update(aad)
            mac.pad16()
            self.key = copy key
            ctr = ChaCha20Poly1305.counter(nonce, 1)
            ks = InlineArray(repeating: 0)
            used = ChaCha20.blockSize
            self.mac = mac
            self.aad = UInt64(aad.count)
            len = 0
        }

        /// Encrypts the next piece of plaintext in place.
        public mutating func encrypt(_ data: inout MutableSpan<UInt8>) {
            crypt(&data)
            mac.update(data.span)
        }

        /// Decrypts the next piece of ciphertext in place.
        public mutating func decrypt(_ data: inout MutableSpan<UInt8>) {
            mac.update(data.span)
            crypt(&data)
        }

        mutating func crypt(_ data: inout MutableSpan<UInt8>) {
            len = len &+ UInt64(data.count)
            var i = 0
            while i < data.count {
                if used == ChaCha20.blockSize {
                    ks = ChaCha20.block(key: key, counter: ctr)
                    // The 32-bit block counter wraps alone (RFC 8439 §2.4).
                    let low = UInt32(truncatingIfNeeded: ctr) &+ 1
                    ctr = (ctr & ~UInt128(UInt32.max)) | UInt128(low)
                    used = 0
                }
                data[i] ^= ks[used]
                used += 1
                i += 1
            }
        }

        /// The tag.
        public mutating func finish() -> InlineArray<16, UInt8> {
            mac.pad16()
            var lens = InlineArray<16, UInt8>(repeating: 0)
            storeLE64(&lens, 0, aad)
            storeLE64(&lens, 8, len)
            mac.update(lens.span)
            let tag = mac.finish()
            zeroize()
            return tag
        }

        /// Clears the key, keystream and MAC key (what Rust's `Drop` does).
        public mutating func zeroize() {
            wipe(&key, to: InlineArray(repeating: 0))
            wipe(&ks, to: InlineArray(repeating: 0))
            mac.zeroize()
        }
    }

    /// Encrypts `data` in place; returns the tag.
    public static func seal(
        key: borrowing InlineArray<32, UInt8>, nonce: borrowing InlineArray<12, UInt8>,
        aad: Span<UInt8>, data: inout MutableSpan<UInt8>
    ) -> InlineArray<16, UInt8> {
        var s = Stream(key: key, nonce: nonce, aad: aad)
        s.encrypt(&data)
        return s.finish()
    }

    /// Checks `tag` and decrypts `data` in place; `false` (and `data`
    /// untouched) if the tag is wrong.
    public static func open(
        key: borrowing InlineArray<32, UInt8>, nonce: borrowing InlineArray<12, UInt8>,
        aad: Span<UInt8>, data: inout MutableSpan<UInt8>, tag: borrowing InlineArray<16, UInt8>
    ) -> Bool {
        var s = Stream(key: key, nonce: nonce, aad: aad)
        s.mac.update(data.span)
        s.len = UInt64(data.count)
        let computed = s.finish()
        if !ctEq(computed.span, tag.span) {
            return false
        }
        var d = Stream(key: key, nonce: nonce, aad: Span<UInt8>())
        d.crypt(&data)
        d.zeroize()
        return true
    }
}
