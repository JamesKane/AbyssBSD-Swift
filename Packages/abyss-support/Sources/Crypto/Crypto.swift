// SPDX-License-Identifier: BSD-2-Clause
// Port of AbyssBSD-Rust lib/crypto/src/lib.rs (9a63d8e).
//
// Cryptographic primitives: the ChaCha20 stream cipher (RFC 8439) and
// the BLAKE2b hash (RFC 7693), as FreeBSD's fxrng uses them; SHA-1, for
// identifiers FreeBSD derives with it; and what kernel TLS needs: AES
// (FIPS 197) in CBC and GCM modes, ChaCha20-Poly1305, SHA-256, SHA-384,
// and HMAC.
//
// Pure, constant-time where it matters (no data-dependent branches or
// table lookups), and checked against the published test vectors. The
// CPU's AES and carry-less multiply instructions are `sys/crypto`'s,
// through the `GcmEngine` and `CbcEngine` protocols.
//
// Differences from Rust, for the whole module (each file lists its own too):
// - Rust's modules (`aes`, `gcm`, `sha256`, ...) are types or caseless enums
//   (`Aes`, `Gcm`, `Sha256`, `ChaCha20Poly1305`, `Hmac`, ...) in one Swift module,
//   because their constants and `Stream`s share names. A module's free functions
//   (`sha256::digest`, `gcm::seal`) are static functions on the type.
// - `[u8; N]` is `InlineArray<N, UInt8>`, `&[u8]` is `Span<UInt8>` and `&mut [u8]` is
//   `inout MutableSpan<UInt8>`. Where Rust returns a slice, Swift returns a `Span`.
// - Drop-time zeroing. Rust's `impl Drop` clears keys and key-derived state. In
//   Swift 6.4.0 `self` is immutable inside a `deinit` (`cannot assign to property:
//   'self' is immutable`), and this module's unsafe ceiling is zero, so no `deinit` can
//   write. Types that hold key material and have a Rust `Drop` are `~Copyable` (as
//   Rust's are not `Copy`), so a copy is always explicit; they are cleared at the end
//   of their `consuming` `finish` methods, and every explicit `fill(0)` on a
//   temporary is kept. A value dropped without `finish` is not cleared.
// - Hand-written `Debug` impls (which never print a key) are not ported: nothing in
//   the baseline formats these types (§4.3).
// - Lengths and counters (`len`, `aad * 8`, `t`) use wrapping operators (`&+`, `&*`),
//   as Rust's release build does; none can be reached by a real buffer.
// - `core::hint::black_box` in `ctEq` is a call to a `@inline(never)` function that
//   returns its argument.

/// A hash function, for `Hmac`.
public protocol Hash {
    /// Bytes per input block.
    static var blockLength: Int { get }
    /// Bytes in the digest.
    static var digestLength: Int { get }
    init()
    mutating func update(_ data: Span<UInt8>)
    /// Writes the digest to the first `digestLength` bytes of `out` (Rust's
    /// `type Digest` is not expressible as a protocol-level array type).
    consuming func finish(into out: inout MutableSpan<UInt8>)
}

@inline(never)
func blackBox(_ x: UInt8) -> UInt8 { x }

/// Whether `a` and `b` are equal, in time that depends only on their
/// lengths.
public func ctEq(_ a: Span<UInt8>, _ b: Span<UInt8>) -> Bool {
    if a.count != b.count { return false }
    var d: UInt8 = 0
    var i = 0
    while i < a.count {
        d |= a[i] ^ b[i]
        i += 1
    }
    return blackBox(d) == 0
}
