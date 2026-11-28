// SPDX-License-Identifier: BSD-2-Clause
// Port of AbyssBSD-Rust lib/crypto/src/gcm.rs (9a63d8e).
//
// GCM (NIST SP 800-38D) with 96-bit nonces and 16-byte tags, the form
// TLS uses, over any `GcmEngine`: this file's software one, or the CPU's
// instructions (`sys/crypto`).
//
// `Gcm.Stream` takes the text in pieces of any length, so a record spread
// over buffers is encrypted where it lies.
//
// Differences from Rust:
// - The module is the caseless enum `Gcm`; `TAG` and `NONCE` are `tagLength` and
//   `nonceLength`; `Engine` is the protocol `GcmEngine` (declared outside the enum, and
//   `~Copyable` so that `Soft`, which holds an `Aes`, conforms).
// - `Stream<'a, E>` holds `&'a E`: `Stream<E>` is `~Escapable` and holds `let e: Ref<E>`
//   (`Ref` exists in 6.4.0, only `Borrow` does not; probed, no `unsafe` needed), so `init`
//   takes the engine and `encrypt`, `decrypt` and `finish` take none, as in Rust.
// - `Stream` is `~Copyable` (no `Clone` in Rust, and `Drop` clears `ks` and `y`; Swift 6.4
//   cannot write in `deinit`, see Crypto.swift, so `finish` (mutating) clears them and `zeroize()`
//   does so on request).
// - `Soft` is `~Copyable` (its `Aes` and `Ghash` are); its field `ghash` is `gh`, since the
//   protocol method has that name. The derived `Debug` impls are dropped (see Crypto.swift).
// - `inc32`'s counter and the `ghash` of whole blocks match Rust; partial blocks are
//   addressed by offsets into the one `MutableSpan` rather than `split_at_mut`.
// - `seal`'s and `open`'s lengths use `&*` and `&+` as Rust's release build wraps
//   (see Crypto.swift).

/// A keyed block cipher in counter mode and GHASH.
public protocol GcmEngine: ~Copyable {
    /// Encrypts `ctr` in place.
    func encryptBlock(_ ctr: inout InlineArray<16, UInt8>)
    /// XORs `data`, whole blocks, with the keystream from `ctr`, adding
    /// one to its last 32 bits (big-endian, wrapping) for each block.
    func ctr32(_ ctr: inout InlineArray<16, UInt8>, _ data: inout MutableSpan<UInt8>)
    /// Folds `data`, whole blocks, into `y`.
    func ghash(_ y: inout InlineArray<16, UInt8>, _ data: Span<UInt8>)
}

/// AES-GCM.
public enum Gcm {
    /// Bytes in a tag.
    public static let tagLength = 16
    /// Bytes in a nonce.
    public static let nonceLength = 12

    /// AES-GCM in software.
    ///
    /// A value dropped without `zeroize()` is not cleared, unlike Rust's `Drop` on its fields.
    public struct Soft: GcmEngine, ~Copyable {
        var aes: Aes
        var gh: Ghash

        /// A 16-, 24-, or 32-byte key; `nil` for another length.
        public init?(key: Span<UInt8>) {
            guard let aes = Aes(key: key) else { return nil }
            var h = InlineArray<16, UInt8>(repeating: 0)
            aes.encryptBlock(&h)
            gh = Ghash(h: h)
            wipe(&h, to: InlineArray(repeating: 0))
            self.aes = aes
        }

        public func encryptBlock(_ ctr: inout InlineArray<16, UInt8>) {
            aes.encryptBlock(&ctr)
        }

        public func ctr32(_ ctr: inout InlineArray<16, UInt8>, _ data: inout MutableSpan<UInt8>) {
            var off = 0
            while off + 16 <= data.count {
                var k = ctr
                aes.encryptBlock(&k)
                var i = 0
                while i < 16 {
                    data[off + i] ^= k[i]
                    i += 1
                }
                Gcm.inc32(&ctr)
                off += 16
            }
        }

        public func ghash(_ y: inout InlineArray<16, UInt8>, _ data: Span<UInt8>) {
            gh.update(&y, data)
        }

        /// Clears the key material (what Rust's `Drop` on the fields does).
        public mutating func zeroize() {
            aes.zeroize()
            gh.zeroize()
        }
    }

    /// Adds one to the last 32 bits of `ctr`.
    public static func inc32(_ ctr: inout InlineArray<16, UInt8>) {
        let n = loadBE32(ctr.span, 12) &+ 1
        storeBE32(&ctr, 12, n)
    }

    /// An encryption or decryption in progress.
    ///
    /// A value dropped without `zeroize()` (or `finish`) is not cleared, unlike Rust's `Drop`.
    public struct Stream<E: GcmEngine & ~Copyable>: ~Escapable, ~Copyable {
        /// The engine this stream borrows for its life.
        let e: Ref<E>
        /// The next counter block.
        var ctr: InlineArray<16, UInt8>
        /// The first counter block, which encrypts the tag.
        var j0: InlineArray<16, UInt8>
        var y: InlineArray<16, UInt8>
        /// Keystream for a partial block, from `ks[used...]`.
        var ks: InlineArray<16, UInt8>
        var used: Int
        /// Ciphertext of a partial block, not yet hashed.
        var part: InlineArray<16, UInt8>
        var aad: UInt64
        var len: UInt64

        /// Starts with `nonce` and the additional data `aad`.
        @_lifetime(borrow e)
        public init(
            _ e: borrowing E, nonce: borrowing InlineArray<12, UInt8>, aad: Span<UInt8>
        ) {
            var j0 = InlineArray<16, UInt8>(repeating: 0)
            var i = 0
            while i < Gcm.nonceLength {
                j0[i] = nonce[i]
                i += 1
            }
            j0[15] = 1
            var ctr = j0
            Gcm.inc32(&ctr)
            var y = InlineArray<16, UInt8>(repeating: 0)
            let whole = aad.count & ~15
            e.ghash(&y, aad.extracting(0..<whole))
            if whole < aad.count {
                var last = InlineArray<16, UInt8>(repeating: 0)
                i = 0
                while whole + i < aad.count {
                    last[i] = aad[whole + i]
                    i += 1
                }
                e.ghash(&y, last.span)
            }
            self.e = Ref(e)
            self.ctr = ctr
            self.j0 = j0
            self.y = y
            ks = InlineArray(repeating: 0)
            used = 16
            part = InlineArray(repeating: 0)
            self.aad = UInt64(aad.count)
            len = 0
        }

        /// Encrypts the next piece of plaintext in place.
        public mutating func encrypt(_ data: inout MutableSpan<UInt8>) {
            crypt(&data, encrypt: true)
        }

        /// Decrypts the next piece of ciphertext in place.
        public mutating func decrypt(_ data: inout MutableSpan<UInt8>) {
            crypt(&data, encrypt: false)
        }

        mutating func crypt(_ data: inout MutableSpan<UInt8>, encrypt: Bool) {
            let n = data.count
            len = len &+ UInt64(n)
            var pos = 0
            // The rest of a partial block.
            if used < 16 {
                let take = min(16 - used, n)
                var i = 0
                while i < take {
                    let c = encrypt ? data[i] ^ ks[used + i] : data[i]
                    data[i] ^= ks[used + i]
                    part[used + i] = c
                    i += 1
                }
                used += take
                if used == 16 {
                    let p = part
                    e.value.ghash(&y, p.span)
                }
                pos = take
            }
            let whole = (n - pos) & ~15
            if whole > 0 {
                var blocks = data._mutatingExtracting(pos..<pos + whole)
                if !encrypt {
                    e.value.ghash(&y, blocks.span)
                }
                e.value.ctr32(&ctr, &blocks)
                if encrypt {
                    e.value.ghash(&y, blocks.span)
                }
            }
            let tail = pos + whole
            if tail < n {
                ks = InlineArray(repeating: 0)
                var ksm = ks.mutableSpan
                e.value.ctr32(&ctr, &ksm)
                part = InlineArray(repeating: 0)
                var i = 0
                while tail + i < n {
                    let c = encrypt ? data[tail + i] ^ ks[i] : data[tail + i]
                    data[tail + i] ^= ks[i]
                    part[i] = c
                    i += 1
                }
                used = n - tail
            }
        }

        /// The tag.
        public mutating func finish() -> InlineArray<16, UInt8> {
            if used < 16 {
                var i = used
                while i < 16 {
                    part[i] = 0
                    i += 1
                }
                let p = part
                e.value.ghash(&y, p.span)
            }
            var lens = InlineArray<16, UInt8>(repeating: 0)
            storeBE64(&lens, 0, aad &* 8)
            storeBE64(&lens, 8, len &* 8)
            e.value.ghash(&y, lens.span)
            var t = j0
            e.value.encryptBlock(&t)
            var i = 0
            while i < 16 {
                t[i] ^= y[i]
                i += 1
            }
            zeroize()
            return t
        }

        /// Clears the keystream and hash state (what Rust's `Drop` does).
        public mutating func zeroize() {
            wipe(&ks, to: InlineArray(repeating: 0))
            wipe(&y, to: InlineArray(repeating: 0))
        }
    }

    /// Encrypts `data` in place; returns the tag.
    public static func seal<E: GcmEngine & ~Copyable>(
        _ e: borrowing E, nonce: borrowing InlineArray<12, UInt8>, aad: Span<UInt8>,
        data: inout MutableSpan<UInt8>
    ) -> InlineArray<16, UInt8> {
        var s = Stream(e, nonce: nonce, aad: aad)
        s.encrypt(&data)
        return s.finish()
    }

    /// Checks `tag` and decrypts `data` in place; `false` (and `data`
    /// untouched) if the tag is wrong.
    public static func open<E: GcmEngine & ~Copyable>(
        _ e: borrowing E, nonce: borrowing InlineArray<12, UInt8>, aad: Span<UInt8>,
        data: inout MutableSpan<UInt8>, tag: borrowing InlineArray<16, UInt8>
    ) -> Bool {
        // Authenticate before releasing any plaintext.
        var s = Stream(e, nonce: nonce, aad: aad)
        let n = data.count
        let whole = n & ~15
        e.ghash(&s.y, data.span.extracting(0..<whole))
        let rest = n - whole
        var i = 0
        while i < rest {
            s.part[i] = data[whole + i]
            i += 1
        }
        s.used = rest == 0 ? 16 : rest
        s.len = UInt64(n)
        var ctr = s.ctr
        let computed = s.finish()
        if !ctEq(computed.span, tag.span) {
            return false
        }
        do {
            var blocks = data._mutatingExtracting(0..<whole)
            e.ctr32(&ctr, &blocks)
        }
        if whole < n {
            var ks = InlineArray<16, UInt8>(repeating: 0)
            var ksm = ks.mutableSpan
            e.ctr32(&ctr, &ksm)
            i = 0
            while whole + i < n {
                data[whole + i] ^= ks[i]
                i += 1
            }
            wipe(&ks, to: InlineArray(repeating: 0))
        }
        return true
    }
}
