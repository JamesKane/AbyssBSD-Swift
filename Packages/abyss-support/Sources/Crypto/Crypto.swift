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
// - Drop-time zeroing (PORTING_SPEC §4.4, ADR-0004). Rust's `impl Drop` clears keys and
//   key-derived state. There is no `deinit` here: in Swift 6.4.0 `self` is immutable inside
//   one, and a store to a dying value may be removed as dead. Instead every type that holds
//   key material has an in-place `mutating func zeroize()` that stores through `wipe` (an
//   opaque `@inline(never) @_optimize(none)` store the optimizer cannot elide). The owner
//   calls `zeroize()` before the value dies; a value dropped without it is not cleared. The
//   `~Copyable` key types (as Rust's are not `Copy`) keep copies explicit. Their `finish`
//   methods (`Poly1305`, `ChaCha20Poly1305.Stream`, `Gcm.Stream`) are `mutating`: they
//   compute the tag, then call `zeroize()`. A listed deviation: using a stream after `finish`
//   is no longer a compile error (its state is all zero). `seal` and `open` wipe their local
//   streams on every exit path, and every temporary that Rust clears is cleared with `wipe`.
// - `MutableSpan._mutatingExtracting` is used where Rust uses `split_at_mut`: 6.4.0 deprecates
//   `extracting(_:)` on `MutableSpan` in its favour.
// - `Gcm.Stream<E>` holds its engine as Rust's `Stream<'a, E>` does, as `let e: Ref<E>` in a
//   `~Escapable` struct (`Ref` exists in 6.4.0 and needs no `unsafe`; only `Borrow` is missing).
// - The hash types (`Sha1`, `Sha256`, `Sha384`, `Sha512`, `Blake2b`) and `Hmac.Key`/`Mac` stay
//   copyable: Rust derives `Clone` for them and hmac.rs clones the keyed states per record.
// - Hand-written `Debug` impls (which never print a key) are not ported: nothing in
//   the baseline formats these types (§4.3).
// - Lengths and counters (`len`, `aad * 8`, `t`) use wrapping operators (`&+`, `&*`),
//   as Rust's release build does; none can be reached by a real buffer.
// - `core::hint::black_box` in `ctEq` is a call to a `@inline(never)` function that
//   returns its argument.

/// Stores `zero` into `x`, where the optimizer cannot see that the value is dead (so it
/// cannot drop the store). Every `zeroize()` goes through it.
@inline(never) @_optimize(none)
public func wipe<T: BitwiseCopyable>(_ x: inout T, to zero: T) { x = zero }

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

@inline(never) @_optimize(none)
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
