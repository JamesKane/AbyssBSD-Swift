---
slice: lib/crypto#1
state: escalated
branch: worktree-wf_4801c6cd-f12-6
---

Escalated to a person by the reviewer. The port reads as functionally faithful, but it drops Rust's key zeroing on drop, and that cannot be fixed inside the module with a zero-unsafe ceiling.

Reason: six Rust types clear key material in `impl Drop`: `Aes`, `Ghash`, `Poly1305`, `chacha20::Stream`, `chacha20poly1305::Stream` and `gcm::Stream`. The Swift types have no `deinit` and clear only in a consuming `finish` or an explicit `zeroize()`. On 6.4.0 a `~Copyable` struct's `deinit` can neither assign a field nor call a mutating method (`'self' is immutable`), so no downstream owner's `deinit` can call `zeroize()` on a stored key either. This affects every Rust `Drop` that writes to `self`, against spec 4.4, so it is a port-wide convention for the owner to set (accept, allow one justified unsafe in these deinits, or another design). It also needs a probe under `tools/probes`.

What the reviewer checked: all 13 Rust files against the 14 Swift files line by line, with no divergence in overflow and wrapping, truncation, bounds and partial-block handling, the `None` path of `Aes::new` and `Soft::new`, or the constant tables. No tests were run, because the slice has none.

Smaller items for the same decision:
- `Gcm.Stream` takes the engine per call instead of holding `&'a E`. The "no stored borrow" and `__lshrti3` claims behind this and the constant-shift code are unprobed. The API shape needs the owner's confirmation, because sys/crypto and sys/ktls will be written against it.
- `Gcm.swift` uses the underscored `_mutatingExtracting` at lines 187 and 283. Use a non-underscored equivalent if one exists, otherwise say in the header why it is needed.
- `Sha256`, `Sha1`, `Sha512`/`Sha384`, `Blake2b`, `Hmac.Key` and `Hmac.Mac` are `#[derive(Clone)]` only in Rust and implicitly Copyable in Swift, and are not listed as deviations (spec 4.4).
- No executed evidence is committed. CBC, AES-192, `decryptBlock`/`decRoundKeys`, piecewise `Gcm.Stream` and `ChaCha20Poly1305.Stream` input, `ChaCha20.Stream.fill`, long-key HMAC, multi-block hashing and full SHA-512 are unrun. Golden vectors (spec 4.8) should cover them, or lib/crypto#2 should land with it.
- Making `Aes`, `Ghash`, `gcm::Soft` and `chacha20::Stream` `~Copyable` (Rust derives `Clone`) looks safe: no `.clone()` on a crypto type turned up in a grep of the baseline's consumers.

Files: `.claude/worktrees/wf_4801c6cd-f12-6/Packages/abyss-support/Sources/Crypto/` and `.build/rust-baseline/9a63d8e/lib/crypto/src/`.
