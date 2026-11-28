---
slice: lib/crypto#1
state: review
worker: port-worker
cycles: 0
tests: 0 of 0 Rust tests ported (the crate's 14 are in lib/crypto#2)
---

Deviations from Rust: listed in the header comments of Crypto.swift (module-wide) and of each file. In short:
Rust modules become types or caseless enums in one module (`Sha256.digest`, `Gcm.seal`, `Hmac.Key<H>`);
`[u8; N]` is `InlineArray`, slices are `Span`/`MutableSpan`; the `Hash` trait's `Digest` associated type becomes
`finish(into:)` writing `digestLength` bytes; `Drop` zeroing cannot run in a `deinit` on 6.4.0 with a zero unsafe
ceiling, so key-holding types are `~Copyable` and are cleared in their consuming `finish`/`zeroize()`;
hand-written `Debug` impls are dropped (nothing formats them); `black_box` is an `@inline(never)` identity;
128-bit values are only shifted by constants (no `__lshrti3` in Embedded).
Tests not carried over: none in this slice (it has no `#[test]`; tests.rs is lib/crypto#2).
Notes for the reviewer: a resumed slice. Before committing, a temporary smoke test (not committed) checked published
vectors: SHA-1/256/384/512(prefix), BLAKE2b-512 "abc", HMAC-SHA256 (RFC 4231 #2), AES-128/256 (FIPS 197),
GCM (NIST test case 2, seal and open), ChaCha20-Poly1305 (RFC 8439 2.8.2, seal and open). All passed.
Embedded builds of Crypto pass on amd64 and arm64.
