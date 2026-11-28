# ADR-0007: port from AbyssBSD-Rust 9a63d8e, with a ledger, and tests as the oracle

- Status: Proposed (substance decided by the owner, 2026-11-28)
- Date: 2026-11-28

## Context

AbyssBSD-Rust has 146 workspace crates, about 498k lines (28k of them generated), 2,080 host
`#[test]`s and 134 in-kernel tests, all at commit `9a63d8e` (2026-11-28). Its
`.claude/worktrees/` holds stale copies that must not be ported. The port is too large for one
change, and "done" has to mean something better than "it compiles".

## Decision

- **The baseline is frozen at `9a63d8e`.** New kernel work happens in Swift only. A fix found in
  the Rust tree later is ported as a change citing its commit.
- **The ledger** (`docs/PORTING.md`) lists every crate with its size, its tests, its unsafe sites,
  its target package, module and tier, and its status. The crate table is generated
  (`abyss ledger`) from one status file per slice (`docs/port/status/`), which a port writes
  in the same change. The slices themselves are `docs/port/plan.json` (`abyss plan`).
- **The baseline is read from a snapshot**, `.build/rust-baseline/9a63d8e/`, extracted from the
  Rust repository's git objects, because the Rust working tree keeps moving (it was already at
  `876b7e1` on 2026-11-28).
- **Port the generators, never their output.** `tools/syscallgen` (12,190 generated lines in
  `lib/abi`) and `tools/rgegen` (15,926 in `drivers/rge`) become Swift generators in
  `abyss-devtools`. So do the Rust `const fn` tables (`abyss tablegen`, ADR-0002).
- **The Rust tests are the oracle.** Each port brings its crate's `#[test]`s along, as
  swift-testing tests, with the same inputs and expected values, and says so in the test file's
  header. In-kernel `ktest!`s become an `@section("ktest") @used` registry of
  `@convention(c)` entries (`repro/p_registry2.swift`). A Rust test that cannot carry over is
  listed in the ledger's notes, with the reason.
- **Order follows the Rust phases**, since each one's exit is what proved the code: leaf libraries,
  then bootproto and the loader, then kernel entry, and so on (`docs/ROADMAP.md`).
- **A slice is done** when all of these hold:
  1. its host tests pass on the pinned toolchain (`tools/dev test`);
  2. its Embedded build passes for **both** arches (`abyss embedded`);
  3. every image check that applies passes (ADR-0004);
  4. from S3 on, the Rust phase's QEMU exit criteria pass on both arches;
  5. from the phase that introduced a benchmark suite, the suite is within parity.

  A host-only pass is not done.
- **Translate, don't transliterate.** The idioms guide decides each idiom. Where Swift wants a
  different shape (no interior mutability, no ARC), the port redesigns, and the ledger's notes
  say so.

## Consequences

- The Rust tree becomes read-only reference material, like `../freebsd-src`.
- Behavioural differences forced by Swift are listed (for example, `Address +` traps in every
  build, where Rust's wraps in release).
