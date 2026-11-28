// SPDX-License-Identifier: BSD-2-Clause
// Port of AbyssBSD-Rust lib/crypto/src/cbc.rs (9a63d8e).
//
// CBC mode (NIST SP 800-38A §6.2) over any `CbcEngine`, for TLS 1.0–1.2's
// AES-CBC suites. Data is whole blocks; padding is TLS's business.
//
// Differences from Rust:
// - `cbc::Engine` is the protocol `CbcEngine`, which may be `~Copyable` so `Aes` conforms.
// - Like Rust's `as_chunks_mut`, a trailing partial block of `data` is left untouched.

/// A keyed block cipher in CBC mode.
public protocol CbcEngine: ~Copyable {
    /// Encrypts `data`, whole blocks, chaining from `iv`; leaves the last
    /// ciphertext block in `iv`.
    func cbcEncrypt(_ iv: inout InlineArray<16, UInt8>, _ data: inout MutableSpan<UInt8>)
    /// Decrypts `data`, whole blocks, chaining from `iv`; leaves the last
    /// ciphertext block in `iv`.
    func cbcDecrypt(_ iv: inout InlineArray<16, UInt8>, _ data: inout MutableSpan<UInt8>)
}

extension Aes: CbcEngine {
    public func cbcEncrypt(_ iv: inout InlineArray<16, UInt8>, _ data: inout MutableSpan<UInt8>) {
        var off = 0
        while off + 16 <= data.count {
            var b = InlineArray<16, UInt8>(repeating: 0)
            var i = 0
            while i < 16 {
                b[i] = data[off + i] ^ iv[i]
                i += 1
            }
            encryptBlock(&b)
            i = 0
            while i < 16 {
                data[off + i] = b[i]
                i += 1
            }
            iv = b
            off += 16
        }
    }

    public func cbcDecrypt(_ iv: inout InlineArray<16, UInt8>, _ data: inout MutableSpan<UInt8>) {
        var off = 0
        while off + 16 <= data.count {
            var c = InlineArray<16, UInt8>(repeating: 0)
            var i = 0
            while i < 16 {
                c[i] = data[off + i]
                i += 1
            }
            var b = c
            decryptBlock(&b)
            i = 0
            while i < 16 {
                data[off + i] = b[i] ^ iv[i]
                i += 1
            }
            iv = c
            off += 16
        }
    }
}
