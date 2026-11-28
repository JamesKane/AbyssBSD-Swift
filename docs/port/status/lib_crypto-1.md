---
slice: lib/crypto#1
state: ported
worker: port-worker
reviewer: port-reviewer
cycles: 2
tests: 0 of 0 Rust tests ported (the crate's 14 are in lib/crypto#2)
---

Deviations from Rust: listed in the header comments of Crypto.swift (module-wide) and of each file. In short:
Rust modules become types or caseless enums in one module (`Sha256.digest`, `Gcm.seal`, `Hmac.Key<H>`);
`[u8; N]` is `InlineArray`, slices are `Span`/`MutableSpan`; the `Hash` trait's `Digest` associated type becomes
`finish(into:)` writing `digestLength` bytes; hand-written `Debug` impls are dropped (nothing formats them);
`black_box` is an `@inline(never) @_optimize(none)` identity; 128-bit values are only shifted by constants
(no `__lshrti3` in Embedded).
- Drop-time zeroing (ruled, §4.4/ADR-0004): no `deinit`, no clearing in consuming methods. `Crypto.wipe(_:to:)` is
  `@inline(never) @_optimize(none)`; Aes, Ghash, Poly1305, ChaCha20.Stream, ChaCha20Poly1305.Stream, Gcm.Stream and
  Gcm.Soft have an in-place `mutating zeroize()` that stores through `wipe`; the key types stay `~Copyable`.
  Poly1305/ChaCha20Poly1305.Stream/Gcm.Stream `finish` are `mutating`: tag, then `zeroize()`. Listed deviation:
  use-after-finish is no longer a compile error (state is all zero). seal/open use `var s`; `finish` wipes it on
  every path, including a failed open. Every temporary Rust clears is cleared with `wipe` (`zeroFill` is gone).
- `Gcm.Stream<E>` is `~Escapable, ~Copyable` and holds `let e: Ref<E>` as Rust's `Stream<'a, E>` holds `&'a E`; `init`
  takes the engine, `encrypt`/`decrypt`/`finish` take none. Re-probed on 6.4.0 (reviewer's correction): `Ref` exists and
  needs no `unsafe`; only `Borrow` is missing. Embedded builds on both arches.
- Clears through `wipe`: the AES key-schedule words `w` and BLAKE2b's `h`, `buf` (and the `full` copy) in `finish`.
  Poly1305 `clone()` stays (Rust derives Clone); nothing calls it. `Gcm.open` calls `ctr32` on the whole blocks
  unconditionally, as Rust does. Every type with `zeroize()` says in its doc comment that a drop without it is not cleared.
- `MutableSpan._mutatingExtracting` kept (6.4.0 deprecates `extracting(_:)` there); noted in the header.
- Hash, Blake2b and Hmac types stay copyable (Rust derives Clone; hmac.rs clones hash state); deviation in header.
- `ChaCha20Poly1305.Stream.finish` calls `mac.finish()` directly (mutating) instead of `mac.clone().finish()`.

Owner obligations for later slices: sys/crypto and sys/ktls call `zeroize()` on the record in place in its
final-release path; sys/random calls `zeroize()` on the per-CPU `ChaCha20.Stream` before reassigning the slot.

Tests not carried over: none in this slice (it has no `#[test]`; tests.rs is lib/crypto#2). Executed evidence for
CBC, AES-192, block decryption, piecewise streams and open, `ChaCha20.Stream.fill` and long-key HMAC arrives with
lib/crypto#2's tests.rs (plan: #2 depends on #1); no new golden vectors are added here.
Notes for the reviewer: cycle 2 re-ran a temporary uncommitted host smoke (swiftc over Sources/Crypto): GCM seal of 16 zero
bytes with the zero key and nonce gives ct 0388dace60b6a392f328c2b971b2fe78 and tag ab6e47d42cec13bdf53a67b21257bddf
(NIST test case 2), and `open` with that tag returns true and restores zeros. Embedded builds of Crypto pass on amd64
and arm64. The cycle-1 smoke (hashes, HMAC, AES, ChaCha20-Poly1305) predates the zeroize rework and was not repeated;
the vectors arrive with lib/crypto#2.
