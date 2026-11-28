# ADR-0004: tiers, and the checks that enforce them

- Status: Proposed
- Date: 2026-11-28

## Context

A Rust `no_std` project has one line: `core` + `alloc` below it, `std` above. A Swift port has
several, because Embedded Swift on 6.4 takes away different things in different places, and most
friction comes from code that crosses a line (idioms guide §1.2, §1.4). Rust enforced its rules with
the compiler and clippy (`forbid(unsafe_code)` in 104 files, `undocumented_unsafe_blocks = "deny"`).
Swift's equivalents are build checks.

## Decision

Every module belongs to one tier, named in its package manifest's comment and in the ledger.

| Tier | Where | Allowed | Forbidden |
|---|---|---|---|
| **kernel** | the kernel image | Embedded; `~Copyable`, `UniqueBox`/`UniqueArray`, `Span`, `InlineArray`, intrusive atomic counts | classes and ARC, `Array`/`String`/`Dictionary`/`Set`, existentials, escaping closures, untyped `throws`, `OptionSet`, key paths, `Double`/`Float` |
| **loader** | `loader-efi` | kernel's rules | **any heap allocation** |
| **lib** | modules the loader, the kernel and the host tests share | the strictest consumer's rules; text forms (`description`) only under `#if !hasFeature(Embedded)` | as loader, unless a module is never linked into the loader |
| **user** | daemons and tools on the installed system: `darwinrun`, `installd`, the installer app | full Swift on FreeBSD, Foundation | — |
| **host** | build tools, generators, tests | full Swift, Foundation, swift-testing | — |

Ownership idioms for kernel and lib follow the idioms guide: `Drop` → `deinit` on `~Copyable`,
except a `Drop` that writes `self` (zeroing), which becomes an owner-called
`mutating func zeroize()`. A 6.4 `deinit` runs on a moved copy and cannot write `self`
(`tools/probes/deinit-zeroize.swift`). Its stores go through `Crypto.wipe`, the one sanctioned use
of `@_optimize(none)`. `Arc<[T]>` of plain data → `Shared.SharedArray` (ADR-0009); other
`Arc` → intrusive counts; `try_reserve` → `Alloc.TryArray` (ADR-0009); `SpinLock<T>` → a lock guarding no value, closure-scoped `withLock`
(6.4 has no interior mutability); `fetch_add` → `wrappingAdd`, never `add`; context tokens
(`Sleepable`, `IrqCx`) → zero-sized `~Copyable` tokens passed `borrowing`; `format_args!` →
`report(_:to: some TextOutput)`; `Result<_, Errno>` → `throws(Errno)`; and an explicit keep-alive
(`_ = consume x`) after any wait that an owner must outlive.

**Checks**, each written in the same change that adopts its rule:

| Check | Enforces | How | Status |
|---|---|---|---|
| `abyss embedded` | lib modules compile as Embedded on every arch; leave no undefined symbol beyond the runtime contract (`mem*`, stack guard, `posix_memalign`/`free`, 128-bit division, `arc4random_buf`); and use no ARC. `EmbeddedRestrictions` allows `Array` and `String`, so each object is linked alone, rooted at its own symbols, with `--gc-sections`, and checked as an image is. `@inlinable` bodies are not in the object, so their ARC is caught only by `check-arc` on the image that uses them. | the driver, `llvm-nm`, `ld.lld`; `abyss selftest` controls | **landed** |
| `abyss check-arc` | no refcounting runtime in a linked image | `llvm-nm` after `--gc-sections`; `abyss selftest` proves it on positive and negative controls | **landed**, runs on each image from S3 |
| no-alloc loader | no `swift_slowAlloc`/`posix_memalign` in `loader.efi` | `ld.lld --why-live` | lands with the loader (S2) |
| `--orphan-handling=error` | every section placed by a linker script | linker flag | lands with the first image |
| unsafe ceiling | Rust's `forbid(unsafe_code)` → a per-module ceiling (0 for most), counted both ways | a lexer count against `docs/unsafe.tsv` | lands with the first kernel module |
| source rules | no `OptionSet`, no `.add(…ordering:)`, a `// SAFETY:` above each `unsafe` in kernel code | source scan in `abyss lint` | lands with the first kernel module |
| SPDX | every source file has its licence header | `tools/dev check` | **landed** |

## Consequences

- Each Rust crate's `forbid(unsafe_code)` becomes a ceiling of zero in `unsafe.tsv` when it is
  ported, so the guarantee is not lost silently.
- `lib` modules must be host-testable *and* Embedded-clean. Logic in the kernel that needs host
  tests is factored into lib modules generic over a "world" protocol (guide §8.3).
