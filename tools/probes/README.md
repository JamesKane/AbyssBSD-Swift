# Compiler probes

Small programs that pin down a compiler behaviour the port depends on. Re-run them on every
toolchain upgrade (ADR-0002) with `tools/probes/run.sh`, and update the table. When a bug is
fixed, relax the rule it backs in docs/PORTING_SPEC.md.

## `swap-uniquearray-local.swift`: generic swap of a `UniqueArray` element with a local

Found 2026-11-28 by Collections' drop-count tests (docs/design/COLLECTIONS.md §6), and reduced
here. `T` is a `~Copyable` struct whose `deinit` decrements a live count; each case should
leave the count at 0.

| Case | Shape | 6.4.0 `-Onone` | 6.4.0 `-O` |
|---|---|---|---|
| A | **generic**: `var e: E? = nil; swap(&array[i], &e); other.append(e)` | **double drop, then a crash** (live −4) | **the compiler crashes** (signal 6) |
| B | the same, concrete (non-generic) | correct | correct |
| C | generic: `other.append(array[i].take())` | correct | correct |
| D | **generic**: `var e: E? = nil; swap(&array[i], &e)`, then `e` dropped | **leak** (live 4) | correct |
| E | generic: `swap(&array[i], &consumingParameter)`, non-optional | correct | correct |
| F | generic: `swap(&a[i], &b[i])` between two arrays | correct | correct |
| G | generic: `swap(&inoutOptional, &local)` without `UniqueArray` | correct | correct |

**The rule it backs** (PORTING_SPEC §4.4): in generic `~Copyable` code, don't swap a
`UniqueArray` element with a local. Use `array[i].take()` and assignment. Swapping two slots
(`swapAt`, case F) is fine. Not yet reported upstream: the owner decides whether to file it.
The Embedded `-Osize` build of the earlier Deque, which used shape A, compiled without the
compiler crash, so whether Embedded code is miscompiled the same way is unknown. The rule
applies everywhere.

All three probes below were found 2026-11-28 and run on 6.4.0. `run.sh` runs every compile and
run under a memory cap (`systemd-run --scope -p MemoryMax=8G -p MemorySwapMax=0`): an uncapped
Embedded compile of a recursive `UniqueBox` graph reached 16.7 GB and killed a session.

## `alloc-failure/`: Embedded growth when `posix_memalign` fails

Found 2026-11-28 while designing Alloc (docs/design/ALLOC.md). `main.swift` is built Embedded on
the host triple (`-enable-experimental-feature Embedded -wmo -parse-as-library -Osize`) against
`shim.c`, whose `posix_memalign` fails with `ENOMEM` on demand and logs the request. It reserves
capacity in a `UniqueArray<Int>`. (The shim is C because it has to replace the C library's symbol,
ADR-0003.)

| Case | Shape | 6.4.0 result |
|---|---|---|
| A | `reserveCapacity(1000)` with the shim failing | **segfault, exit 139**; no trap, no message. The shim logs `posix_memalign(16, 8000)`: alignment 16, size 8000 for 1000 `Int`s |
| B | control: the same program, no failure | runs to completion |

Why: the Embedded runtime's `swift_slowAlloc` is a **weak** definition (`llvm-nm` prints
`W swift_slowAlloc` on the object) that ignores `posix_memalign`'s return value, so the stdlib
dereferences the null pointer it left behind. `run.sh` checks the `W`.

**The rule it backs** (ADR-0009 §1): the kernel runtime must provide a strong `swift_slowAlloc`
that traps on failure, so an infallible stdlib growth never sees null. Fallible allocation goes
through Alloc's `Heap.allocate`, never through the stdlib's own growth.

## `deinit-zeroize.swift`: which spellings of "zero it on drop" reach the secret

Found 2026-11-28 while porting Rust `Drop` impls that zero key material. `deinit` runs on a moved
copy of `self` (the SIL starts `alloc_stack $Self; copy_addr [take] %0 to [init] %1`), and
`consuming` copies `self` too (`rep movsb` / `memcpy`), so only a `mutating` method reaches the
real storage. Cases C to E run on the host at `-Onone` and `-O`; F and G are Embedded `-Osize`
objects for both triples, and `run.sh` greps the disassembly of the `seal*` functions.

| Case | Shape | 6.4.0 result |
|---|---|---|
| A | assign a field in a `~Copyable` struct's `deinit` | compile error: `cannot assign to property: 'self' is immutable` (negative control) |
| B | call a `mutating` method in `deinit` | compile error: `cannot use mutating member on immutable value: 'self' is immutable` |
| C | field wrapper whose `deinit` stores through `Atomic`, value on the heap | original heap bytes **unchanged** after destroy (`-Onone`, `-O`) |
| D | `consuming func finish()` that wipes | heap bytes **unchanged** (`-Onone`, `-O`) |
| E | `mutating func zeroize()` on heap storage | **wiped** (positive control; `-Onone`, `-O`) |
| F | plain and `@inline(never)` wipe of a dying stack local, Embedded `-Osize`, amd64 and arm64 | the wipe is never called and `seal*` holds no zeroing store (the `@inline(never)` body is still emitted, but unreferenced) |
| G | `@inline(never) @_optimize(none)` wipe of a dying local, same builds | the call to the wipe is present (positive control) |

**The rule it backs** (PORTING_SPEC §4.4): a `Drop` that writes `self` is ported as
`mutating func zeroize()` called through a `wipe` helper marked `@inline(never) @_optimize(none)`,
never as a `deinit` or a `consuming` method.

## `shared-array/`: `Arc<[T]>` and an owned-storage array without ARC, in Embedded

Found 2026-11-28. This is the probe behind docs/design/SHARED.md and ADR-0009. `Shared/` holds
`SharedBytes` (one allocation: header with an atomic count and length, then the elements) and
`TryArray` (a growable array that owns its storage, fallible reserve). `Client/` is the shapes
lib/aml needs (an interpreter over an arena, with `unsafe`-free client code) plus a host `main`.
`Rec/` is a separate client module: an aml-shaped recursive `~Copyable` enum
(`Value { integer, buffer(SharedBytes), package(TryArray<Value>), reference(TryArray<Value>),
method }`) with a recursive `clone() throws(AllocError)`.

| Check | 6.4.0 result |
|---|---|
| `Shared`, `Client`, `Rec` compile with the driver's Embedded flags, amd64 and arm64 | pass, 132 to 145 MB peak each (`/usr/bin/time -f %M`) |
| the `--gc-sections` linked image has no `swift_retain`, `swift_release`, `swift_allocObject` | none (the `.o` files carry only the runtime's weak definitions) |
| undefined symbols of the image | only `posix_memalign`, `free`, `memcpy` and `__stack_chk_*` |
| host run, `-Onone` and `-O` (Client's `main`) | live count 0 at the end |

The recursive graph through `UniqueBox` is **not** included: it exceeds 8 GB (it reached 16.7 GB
uncapped; tracked as lib/aml#1). The same graph through the owned-storage array (`Rec/`) compiles
in about 0.16 s and 136 MB.

**The rule it backs** (ADR-0009): shared immutable slices are `SharedBytes`-style single
allocations, and recursive `~Copyable` structures are built on an owned-storage array, not on
`UniqueBox`.
