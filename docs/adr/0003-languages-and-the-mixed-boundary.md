# ADR-0003: Swift first; C and assembly only where Swift cannot reach

- Status: Proposed
- Date: 2026-11-28

## Context

The goal of the rewrite is fewer languages in the stack. Today the stack is Rust (kernel, loader,
tools) plus Swift (Otorongo) plus C (FreeBSD userland, cairo, Mesa and the other libraries the
desktop links). The rewrite removes Rust.

It does not remove C or assembly, and this ADR says so plainly. AbyssBSD-Rust has **no** C or
assembly outside `tests/`: `asm!`, `global_asm!`, `extern "efiapi"`, `#[repr(C)]` and `offset_of!`
cover everything. Swift 6.4 has none of those. The idioms guide (§7.2) lists the jobs that move.
In VectraOS they are about 10k lines of necessary C and assembly, plus ~4.5k lines of layout
headers:

| Job | Swift 6.4 cannot | So it is |
|---|---|---|
| privileged instructions, barriers (179 `asm!`) | inline assembly | `static inline` C with `__asm__` in per-arch headers (it inlines, `repro/p_inline_asm.swift`) |
| vectors, entry, SMP, context switch, user copy (21 `global_asm!`) | module assembly with operands | `.S` files; `const` operands become `#define`s checked by `static_assert` |
| UEFI entry and calls (`extern "efiapi"`) | declare `ms_abi` | a C shim (`boot/entry.c` shape) |
| ABI layouts shared with asm, firmware, FreeBSD (459 `#[repr(C)]`, 162 size asserts) | compile-time layout asserts | C headers with `static_assert`, imported into Swift |
| large static tables and stacks | `@section` with `(repeating:)` | assembly `.bss` or C |
| `mem*`, `__udivti3`, stack guard | (supplied by `compiler_builtins` in Rust) | `lib/rt` C |
| per-function target features | `#[target_feature]` | C files |
| atomics on foreign memory | `AtomicU32::from_ptr` | a C header |

## Decision

1. **Swift everywhere it can be.** C23 and assembly only for the jobs above, and for jobs a
   later toolchain finding adds.
2. **Every `.c`, `.h` and `.S` file opens with why it is not Swift.** Reviews reject "it was
   easier". The headers are the to-do list for each new toolchain (ADR-0002).
3. **C headers own ABI layouts** that assembly, firmware, another image or FreeBSD userland read.
   Swift imports them. Every offset that assembly uses is a `#define` checked by `static_assert`.
   The Rust tree's `abi-check` (layouts against FreeBSD's own headers, on the build server) is
   kept, run against these headers.
4. **No other languages.** No Python (VectraOS manages without), no CMake (ADR-0008), no shell
   beyond small drivers like `tools/dev`. Generated sources come from Swift generators.
5. **Nothing third-party on the device** below userland (R-ADR-0002's principle). Above it, the
   distribution ships FreeBSD base and packages as they are. That is where C stays, and it is not
   ours to rewrite (Rust M-U's question, deferred).
6. The count of C and assembly lines is reported by the ledger (`docs/PORTING.md`), per job, so
   the cost of the boundary stays visible.

## Consequences

- A Swift kernel is mixed, and its C is reviewed as carefully as its `unsafe` Swift.
- The guide's rfcs 01–04, 08 and 12, if accepted upstream, each delete a row of the table above.
