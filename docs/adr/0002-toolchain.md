# ADR-0002: Swift 6.4.0, Embedded, and the experimental features accepted

- Status: Proposed
- Date: 2026-11-28

## Context

R-ADR-0003 banned nightly Rust. Swift has no equivalent split: Embedded Swift itself is
`-enable-experimental-feature Embedded`, so a ban on "experimental" would ban the kernel.
Miscompiles and crashes are version-specific. On this machine swiftly's default 6.3.1 crashes compiling Embedded
atomics (VectraOS `CLAUDE.md`). Otorongo uses 6.4 from FreeBSD's `swift6` package.

## Decision

- **One pinned toolchain**: Swift **6.4.0**, recorded in `.swift-version`, found through swiftly
  (or `$ABYSS_TOOLCHAIN`). That is the version rust-to-swift-idioms' `repro/` was run on. Use the
  clang, ld.lld and llvm tools bundled with it, never the system's.
- **Embedded triples**: `x86_64-unknown-none-elf` and `aarch64-none-none-elf`. RV64 (Day 2) uses
  `riscv64-none-none-eabi` when it is probed.
- **Experimental features accepted**: `Embedded` and `Lifetimes`, in the kernel, the loader and
  [lib] code. `_Volatile` is accepted in the kernel only, behind one `Mmio` module, until SE-0556
  `Volatile` ships; then the module is changed in one place. Every other experimental or
  underscored feature needs an amendment here first.
- **Flags for every Embedded module** (the driver's `embeddedFlags`, ADR-0008):
  `-parse-as-library -wmo -Osize -strict-memory-safety -Werror StrictMemorySafety
  -Werror EmbeddedRestrictions -Wwarning PerformanceHints -enforce-exclusivity=unchecked
  -function-sections`, with `-Xcc -mno-red-zone -mno-sse -mno-mmx` on amd64 and
  `-Xcc -mgeneral-regs-only` on arm64.
- **Images are always `-Osize`**, debug builds included, as the Rust kernel was optimised in debug
  (`[profile.dev.package.kernel]`). On 6.4, whether a global is statically initialised depends on
  the optimiser (`repro/p_global2.swift`). Literal `InlineArray` globals are static at every level
  (probed here 2026-11-28: an 8 KB table lands in `.rodata` at `-Onone` too), so tables are
  generated as literals (ADR-0008, `abyss tablegen`).
- **Host tools and tests** use the same toolchain with full Swift and swift-testing.
- **Toolchain upgrades** are a change of their own. Re-run the idioms `repro/` probes and
  `tools/dev ci`, re-read every C and assembly file's header against the release notes
  (ADR-0003), and update this ADR. Bucket 3 of `rfcs/README.md` there lists what 6.5 may lift
  (high-half ARC, `Mutex`, `withVaList`, `@section` on functions).

## Consequences

- No floating point in the amd64 kernel. Nothing warns about it: Swift falls back to x87.
- `-enforce-exclusivity=unchecked` loses Rust's aliasing guarantee wherever a `&mut` became a
  pointer addressor. Review covers that; nothing checks it.
- FreeBSD hosts (self-hosting, R-ADR-0004's userland) need a 6.4.0 `swift6` with the Embedded
  stdlib for both triples. Check it before P11 depends on it.
