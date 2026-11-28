# Porting spec: the rules every slice follows

- Status: Draft, 2026-11-28. Precedence: the ADRs, then this spec, then the idioms guide
  (`~/Projects/OS/rust-to-swift-idioms/guide/`), then the Rust source.
- Used by: the `port-slices` workflow (`.claude/workflows/port-slices.js`): its workers
  (`.claude/agents/port-worker.md`), its reviewers (`.claude/agents/port-reviewer.md`), and the
  gate (`abyss slice-check`). A human porting by hand follows the same rules.

## 1. Sources

- **The Rust baseline is `9a63d8e`**, read from
  `/home/jkane/Projects/desktop/AbyssBSD/.build/rust-baseline/9a63d8e/` in the main checkout
  (`abyss plan` extracts it from the Rust repository's git objects; `.build/` is git-ignored,
  so a worktree has no copy of its own: use the absolute path). Never read
  `~/Projects/OS/AbyssBSD-Rust`'s working tree: it has moved past the baseline. Never write
  to it.
- Commits after the baseline (`git -C ~/Projects/OS/AbyssBSD-Rust log 9a63d8e..`) are ported
  later, forward, as their own changes citing the commit (ADR-0007).
- The behavioural reference for a subsystem is the Rust tree's `docs/*.md` for it, then FreeBSD's
  source (`~/Projects/OS/freebsd-src`). Never GPL code.

## 2. Slices

`abyss plan` cuts the workspace into **slices** (`docs/port/plan.json`, readable as
[port/SLICES.md](port/SLICES.md)): at most 2,000 lines of Rust from one crate, so that one worker
ports one slice in one pass.

| Layer | What | Crates |
|---|---|---|
| **L0** | leaf types, constants, errors, byte formats, parsers, generators | `lib/*`, `boot/bootproto`, `kernel/table`, `tools/*`, and the new items in §6 |
| **L1** | subsystems and drivers | `sys/*`, `drivers/*`, `arch/*`, `platform/*`, `boot/efi`, `lib/{pt,iommu,ktest,regs}` |
| **L2** | orchestration: the kernel proper, the loader, the driver | `kernel`, `boot/loader-efi`, `xtask` |

- **Edges.** A slice needs every crate its crate depends on, fully ported (`crates`), and the
  slices of its own crate that hold the modules its files name through `crate::` or `super::`
  (`deps`). A large file is cut at item boundaries into ranged parts (`range`).
- **Chains.** When one module, one reference cycle, or one large file spreads over several
  slices, its parts may refer forward to one another, and no part builds alone. Those slices
  form a **chain** (`chain`, named by its first slice). A chain is one **unit**: its links are
  ported in order in one worktree, each by a fresh worker. The gate runs once, after the last
  link, and review is link by link.
- **Kinds.** `port` is the usual kind. `generated` means don't port the file: run the ported
  generator and check its output in. `new` is new work with no Rust source (§6), designed in
  the main session with the owner, never by the workflow.
- **Blocked crates** (`blockedBy`) wait for a convention that has no exemplar yet: the C and
  assembly boundary (S2/S3), the C-header layout exemplar (`lib/abi`), and the kernel module
  split (S3). The generators (`tools/*`) are also blocked: they are hand ports, because
  `abyss-devtools`' manifest is hand-written. The workflow never starts a blocked slice. A person
  sets the convention, then removes the block in `target(for:)`
  (`Packages/abyss-devtools/Sources/PortPlan/Slicer.swift`).
- `abyss ready` lists the units that may start now.

## 3. Shared files are generated, never edited

Parallel workers would otherwise conflict on these. Each comes from a command, and `tools/dev
check` fails if a file is stale:

| File | From |
|---|---|
| `Packages/<pkg>/Package.swift` (all but `abyss-devtools`) | `abyss packages`: the plan plus the module directories present |
| the Embedded module list, the package order | the same, at run time |
| `docs/port/plan.json`, `docs/port/SLICES.md` | `abyss plan` |
| the crate table in `docs/PORTING.md` | `abyss ledger`, from `docs/port/status/*.md` |
| tables Rust built with `const fn` | `abyss tablegen` (`Sources/TableGen`) |

A worker adds `Sources/<Module>/` and `Tests/<Module>Tests/`, then runs `tools/dev abyss
packages`. It never edits another module, another package's manifest, `tools/dev`, the driver, or
the docs, except its own status file.

## 4. Conventions

### 4.1 Numbers

| Rust | Swift | Note |
|---|---|---|
| `u8`…`u64`, `i8`…`i64` | `UInt8`…`UInt64`, `Int8`…`Int64` | same width, always |
| `usize` / `isize` | `Int` for counts, lengths, indices and offsets; `UInt` only for a machine word that is genuinely unsigned (an address width) | Swift collections index with `Int` |
| `u128` | `UInt128` | division needs `__udivti3` from lib/rt (ADR-0003) |
| `a + b` | `a + b` **only if** Rust could not overflow there; Swift traps in every build, Rust wraps in release | the reviewer checks each one |
| `wrapping_add`, `wrapping_mul`, … | `&+`, `&*`, `&-`, `&<<` | |
| `checked_add` | `addingReportingOverflow`, returning `nil` or throwing | |
| `saturating_*` | written out, or a small helper in the module | |
| `x as u32` (narrowing) | `UInt32(truncatingIfNeeded: x)` | a plain `UInt32(x)` **traps** |
| `x as u64` (widening) | `UInt64(x)` | |
| `u32::try_from(x)?` | `guard let v = UInt32(exactly: x) else { throw … }` | |
| `from_le_bytes` / `to_le_bytes` | assemble from bytes, or `RawSpan` loads of standard integer types | no struct loads from bytes on 6.4 (guide §5.5) |
| `f32`, `f64` | **none in kernel, loader or lib code** | the baseline has none |

### 4.2 Errors and absence

| Rust | Swift |
|---|---|
| `Result<T, E>` | `throws(E) -> T` (typed throws). Never untyped `throws` in Embedded tiers |
| `?` | `try` |
| `From<E1> for E2` plus `?` | one `do throws(E1) { … } catch { throw E2(error) }` adapter at the boundary |
| `Option<T>` | `T?` |
| `panic!` / `unwrap` on **untrusted input** | forbidden: throw (Rust's rule, kept) |
| `panic!` on a broken invariant | `preconditionFailure("…")` with the same message |
| `debug_assert!` | `assert` |
| `Errno` (`lib/abi`) | an `enum Errno: Int32, Error` once `lib/abi` is ported. Until then a crate that needs it is not ready (the DAG enforces it) |

### 4.3 Types

| Rust | Swift |
|---|---|
| `struct` (plain data) | `struct`, `@frozen` and `BitwiseCopyable` where the layout is part of the API |
| newtype `struct PhysAddr(u64)` | a generic tagged struct (`Address<Space>`, see `Addr`) or a single-field struct with `rawValue` |
| `enum` with payloads | `enum` with associated values; in kernel code keep payloads trivial |
| flag constants | `static let` on a `struct` with `rawValue` and `|`/`&` operators. **Never `OptionSet`** in Embedded tiers |
| `trait` | `protocol`. Generic use (`some P`, `<T: P>`) in Embedded tiers; `any P` only in host and user code |
| `&dyn Trait`, `Box<dyn Trait>` | a generic parameter, or a closed `enum` when the set of conformers is fixed; host code may use `any P` |
| `impl Display` / `Debug` (hand-written or derived) | conform to `Reportable` and write `report(to:)` by hand (an enum: a `switch` over its case names; docs/design/FMT.md). Host tests compare `reportedText` | **Only for types something prints**: a type Rust derives `Debug` for but never formats needs no report. List it under deviations, and reviewers don't ask for one
| `format!`, `write!(f, …)`, `kprintln!(…)` | interpolation into a `Message` with typed formats: `kprintln("x \(a) at \(b, .prefixedHex(pad: 18))")`, or `out.write(…)` on a `TextOutput`. Specifiers map one to one (docs/design/FMT.md §2.2). ABI-visible text (sysctl strings, names, lines tools parse) writes straight to its destination, never through a truncating `Message`, and must match Rust byte for byte |
| `macro_rules!` | protocol extensions, generic helpers, or generated code; never copy-pasted expansions without saying so |
| `#[repr(C)]` shared with asm, firmware or FreeBSD | a C header with `static_assert`s (ADR-0003). Blocked until the exemplar |
| `const fn` tables | generated literals (`abyss tablegen`), flat, never nested `InlineArray` |
| `static` | `let`; mutable globals `nonisolated(unsafe) var` with a comment on what serialises access |

### 4.4 Ownership, memory and buffers

| Rust | Swift (Embedded tiers) | Swift (host) |
|---|---|---|
| `Vec<T>` | `UniqueArray<T>` (ARC-free; probed 2026-11-28). A `Vec` that is ever `try_reserve`d is a `TryArray<T>` (`Alloc`, docs/design/ALLOC.md) for its whole life | `[T]` |
| `Box<T>` | `UniqueBox<T>` | a value or a class |
| `[T; N]` | `InlineArray<N, T>`, **never iterated with `for … in`** (it copies) | same |
| `&[T]` / `&mut [T]` | `Span<T>` / `MutableSpan<T>`, `inout` | same |
| `String` / `&str` | `StaticString`, or `UniqueArray<UInt8>`/`Span<UInt8>` of UTF-8. Text is bytes | `String` |
| `BTreeMap`, `BTreeSet`, `VecDeque` | `Collections`: `OrderedMap`, `OrderedSet`, `Deque` (docs/design/COLLECTIONS.md). A tuple key becomes a small named `@frozen struct` with a lexicographic `<` | the same, for parity |
| `HashMap` (17 uses, all outside lib) | decided with the kernel split | `Dictionary` |
| `Arc<[T]>` / `Arc<[u8]>` of plain data | `SharedArray<T>` / `SharedBytes` (`Shared`, docs/design/SHARED.md, ADR-0009): `~Copyable`, `clone()`; a struct holding one becomes `~Copyable` with `clone()` | the same, for parity |
| `Arc<T>` (anything else) | an intrusive atomic count in the record, decided with the kernel split ADR | a class |
| `impl Drop` | `deinit` on a `~Copyable` struct; `consuming` plus `discard self` to opt out. **Except a `Drop` that writes `self`** (zeroing key material): a `deinit` can't write `self` and runs on a moved copy, and a `consuming` method copies `self` too. Port it as `mutating func zeroize()`, storing through `Crypto.wipe` (`@inline(never) @_optimize(none)`, so the stores survive), and have the storage owner call it in place before the value dies. A value dropped without it is not cleared; say so in the type's doc comment (`tools/probes/deinit-zeroize.swift`) | same |
| no `Clone`/`Copy` derive or impl on a Rust type | `~Copyable` (move-only, as in Rust): a Swift struct is implicitly copyable, so suppress it. A Rust type that is `Clone` but not `Copy` and is cheap to copy may stay copyable; say so under deviations | |
| iterator chains | index loops in kernel and loader code; chains are fine in lib code if they compile for Embedded without allocating, and in host code | anything |
| `try_reserve` / `try_reserve_exact` → `ENOMEM` | `TryArray.reserve(_:)` / `reserveExact(_:)` `throws(AllocError)`; `VecDeque::try_reserve` → `Deque.reserve(_:) throws(AllocError)`. Never trap on allocation in kernel code. Infallible growth traps (ADR-0009 §1) | |

**Buffer reuse.** Where the Rust code writes into a caller's buffer, keep it that way: take
`inout`/`MutableSpan` and return a count. Don't return a fresh collection (it allocates, and
`PerformanceHints` warns). Don't copy a large value out of a global: reach through it.

**Moving `~Copyable` values (6.4 bug).** In generic code, never swap a `UniqueArray` element
with a local (`var e: E? = nil; swap(&array[i], &e)`). 6.4.0 double-drops or leaks it, and
crashes at `-O` (reproducer: `tools/probes/swap-uniquearray-local.swift`). Use
`array[i].take()` and assignment (`array[i] = consume e`). `swapAt` between two slots is fine.
Test every owner type with a drop counter, as Collections' tests do.

**Keep-alive.** After any wait, DMA or thread hand-off that an owner must outlive, add
`_ = consume owner` or `withExtendedLifetime` (guide §4.2).

### 4.5 Concurrency

| Rust | Swift |
|---|---|
| `AtomicU32` and friends | `Atomic<UInt32>` as a `let`; `fetch_add` → `wrappingAdd`, **never `add`** |
| `Ordering::Relaxed` / `Acquire` / `Release` / `AcqRel` / `SeqCst` | `.relaxed` / `.acquiring` / `.releasing` / `.acquiringAndReleasing` / `.sequentiallyConsistent`, with Rust's comment on every non-SeqCst choice kept |
| `SpinLock<T>` | decided with the kernel split ADR (6.4 has no interior mutability, guide §6.2) |
| `Send` / `Sync` | `Sendable` on host types that cross threads. Embedded code has no actors and no Swift Concurrency; `@unchecked Sendable` needs the same justification Rust's `unsafe impl Sync` had |
| context tokens (`Sleepable`, `IrqCx`) | zero-sized `~Copyable` tokens passed `borrowing` |

### 4.6 Unsafe code

- Under `-strict-memory-safety`, every unsafe use is an `unsafe` expression, with a
  `// SAFETY:` comment above it carrying Rust's justification.
- A crate that was `#![forbid(unsafe_code)]` has a ceiling of **zero** `unsafe` in its module.
  `slice-check` enforces it.

### 4.7 Files, names and comments

- Every source file starts with `// SPDX-License-Identifier: BSD-2-Clause` and then
  `// Port of AbyssBSD-Rust <crate>[/src/<file>] (9a63d8e).` (or `// New: …` for §6 work), then
  the Rust module doc, translated. List every behavioural difference from Rust in that comment.
- One Swift file per Rust file where practical, with the same base name in UpperCamelCase.
- Keep Rust's doc comments (`///` stays `///`) and its non-obvious comments. Don't add comments
  that narrate the port.
- Names follow Swift's API guidelines (`align_up` → `alignUp`, `PhysRange::from_len` →
  `PhysRange(start:length:)`), so long as the mapping stays obvious.

### 4.8 Tests

- swift-testing. **Every Rust `#[test]` becomes an `@Test` with the same name in lowerCamelCase**,
  with the same inputs and the same expected values. A test file starts with
  `// Ported from AbyssBSD-Rust <crate> (9a63d8e).`
- A test that cannot carry over is listed in the status file with the reason. `slice-check`
  requires at least as many `@Test`s as the crate's ported slices have `#[test]`s.
- **Golden vectors.** Where the Rust tests are thin for the code's risk (parsers, checksums,
  arithmetic, encoders), the worker generates vectors from the Rust baseline itself. Write a
  scratch Cargo program outside the repository that depends on the crate at
  `.build/rust-baseline/9a63d8e/<crate>` and prints inputs and outputs. Commit only the vectors,
  under `Tests/<Module>Tests/Fixtures/`, with a README saying how they were made. Never commit
  Rust. **The README carries the generator's full source** and says the worker ran it.
  Vectors written by hand, or copied from earlier output, are not golden vectors. The reviewer
  may re-run the generator (Cargo is installed), and a vector that doesn't reproduce is a
  blocking defect.
- Tests run in well under a second each. No stress or timing tests on the host.

### 4.9 Forbidden

- In kernel, loader and lib code: classes, `Array`/`String`/`Dictionary`/`Set` (outside
  `#if !hasFeature(Embedded)`), existentials, escaping closures, untyped `throws`, `OptionSet`,
  floating point, key paths, Foundation. The Embedded build and `slice-check` catch most of these.
- Anywhere: third-party packages, Python, CMake, new C or assembly (ADR-0003; the C boundary is
  set by its exemplar, not by a slice), and edits outside the slice's module (§3).

## 5. The slice contract

A worker gets one slice, or one link of a chain (§2). It works in its own git worktree, on the
branch the harness made for it. A chain's later links continue in the first link's worktree.

0. In a fresh worktree, start from the integration head without switching branches:
   `git reset --hard port/integration`. (Switching branches could make the harness discard the
   worktree.) For a single slice, or the last link of a chain, write
   `<unit id> port/integration` into `.port-slice` at the worktree root. It is ignored by git,
   and the stop hook reads it. Earlier links of a chain write no marker and run no gate,
   because the module may not build until the last link.
1. Read the slice's Rust files (only its `range`, for a part) and the notes in the plan. Read the
   already-ported modules it imports. If the slice turns out to need a module that isn't
   ported, stop and escalate (step 6).
2. Write `Packages/<pkg>/Sources/<Module>/*.swift` and `Tests/<Module>Tests/*.swift`, following
   §4.
3. Run `tools/dev abyss packages`, then `tools/dev test <pkg>` and `tools/dev embedded <Module>`
   until both pass on both arches.
4. Write `docs/port/status/<id>.md` (the file name is the id with `/` → `_` and `#` → `-`):

   ```
   ---
   slice: lib/guid#1
   state: review
   worker: port-worker
   cycles: 0
   tests: 9 of 9 Rust tests ported
   ---

   Deviations from Rust: (each one, or "none").
   Tests not carried over: (each one with its reason, or "none").
   Notes for the reviewer: (anything uncertain).
   ```
5. Commit everything on the branch: `port(<id>): <module>: <what>` and the attribution line.
   (Each link of a chain commits with its own id, so its reviewer finds it.) Then run
   `tools/dev abyss slice-check <unit id> --base port/integration` and fix whatever it reports
   until it prints `"ok" : true`. A chain is checked by its first slice's id, after the last link.
6. **Escalate, don't guess.** If the slice can't be done within the rules (a missing
   dependency, a construct with no Swift form, a test that can't pass), set `state: escalated`
   in the status file with the reason, delete `.port-slice`, commit, and stop.

## 6. New work: what comes first and what waits

Genuinely new work (no Rust counterpart) waits until after the port, **unless it is harder to
retrofit later than to do now**. That is the case when every later slice would be written
against it, or when it changes the shape of a type that many slices touch.

**Now** (in the plan as `new` slices, which the slices that need them wait for):

| Item | Why now |
|---|---|
| `new/fmt`: `Fmt` (`TextOutput`, integer formatting, `report(_:to:)`) | 287 `format!`/`write!` sites, 32 `Display` impls and 278 `kprintln!` sites. Every Embedded slice that prints is written against it |
| `new/collections`: `Collections` (`OrderedMap`, `OrderedSet`, `Deque`) | 583 `BTreeMap`/`BTreeSet`/`VecDeque` uses. `Dictionary` and `Set` are ARC |
| `new/alloc`: `Alloc` (`AllocError`, `Heap`, `TryArray`; `Deque.reserve`) | 44 `try_reserve` sites; 6.4.0's `UniqueArray` cannot fail (ADR-0009, docs/design/ALLOC.md) |
| `new/shared`: `Shared` (`SharedArray`, `SharedBytes`) | `Arc<[T]>` in `lib/aml`, `kernel/src/proc.rs`, `sys/vfs`, `sys/security`, `sys/net` (ADR-0009, docs/design/SHARED.md) |

**With the port, as seams in the slices that own the types** (the plan puts a `seam:` note on
those slices; the worker adds the hook and the reviewer checks it costs nothing on FreeBSD paths):

- a personality field on `Process`, and per-personality syscall dispatch (`kernel/src/proc.rs`,
  `kernel/src/syscall/`);
- a mapping origin on VM map entries (`sys/vm` map);
- an `altroot` and a case-folding flag on `namei` (`sys/vfs`);
- a list of image activators (`kernel/src/exec.rs`), so `imgact_binmisc` can hand Mach-O to
  `darwinrun`;
- room for a second, personality-specific shared page (`kernel/src/shared_page.rs`).

These are ROADMAP Track M0. Retrofitting them would mean reopening the hottest kernel paths.

**Set by an exemplar before its slices unblock** (a person, not the workflow): the C-header
layout convention (unblocks `lib/abi`); the C and assembly boundary (`arch/*`, `boot/*`,
`lib/regs`); the kernel module split, together with the decisions on `Arc`, `SpinLock<T>` and
`HashMap` (`sys/*`, `drivers/*`, `kernel`).

**After the port:** the macOS personality proper (`MachO`, `Mach`, `darwinrun`, `dyld`, …), the
installer (`InstallPlan`, `installd`, Installer.app), and the distribution (`abyss-dist`, the
live image). None of them changes a type the port writes, and each needs the ported kernel to
run.

## 7. Review

A reviewer is never the worker. It reads the Rust slice and the diff, and answers with a verdict
(the schema is in the workflow). It checks, in this order:

1. **Semantic parity.** Overflow and wrapping (each `+`), truncation and sign (each `as`), error
   paths (an `Err` must stay a throw, never a trap), boundary conditions, and early returns that
   were dropped.
2. **Tests.** Every Rust test is present, with the same values. Nothing was weakened to pass.
   Golden vectors where the risk calls for them.
3. **Tier rules** (§4.9) and the unsafe ceiling. Any `unsafe` carries its justification.
4. **Seams** (§6), where the slice has a `seam:` note.
5. **Scope.** Only the slice's module changed. Nothing the Rust code didn't do was added, and
   nothing it did was left out without being listed.
6. **Fidelity of comments.** Rust's doc comments are kept, and the deviations are listed.

A verdict of `changes` lists concrete defects with file and line. The worker gets **at most 3
review cycles**; after that the slice is escalated to a person.

## 8. Integration

- **Branches.** `port/integration` is the integration branch, checked out in its own worktree
  (`.claude/worktrees/port-integration`), so integration never touches the main checkout. Each
  unit works on its own worktree branch, and the integrator merges units **one at a time**.
- **The gate is re-run on the merged tree.** For each approved unit, the integrator:
  1. notes the integration head (`PRE`), then merges the unit's branch with `--no-ff`. A
     conflict in a generated file (a `Package.swift`) is resolved by taking either side and
     running `tools/dev abyss packages`. A conflict anywhere else aborts the merge, and the unit
     goes back to its worker;
  2. sets `state: ported` (plus the reviewer and the cycle count) in each slice's status file,
     runs `tools/dev abyss ledger`, and commits that as `port(<unit>): ported`. This comes
     before the gate, because `tools/dev ci` checks that the ledger matches the status files;
  3. runs `tools/dev abyss slice-check <unit> --base PRE --integration` (which also admits the
     ledger change and requires `ported`), then `tools/dev ci`;
  4. if either fails, resets `port/integration` to `PRE`, and the unit goes back to its worker
     as a review cycle.
- **Recording.** A declared escalation (the worker's, the reviewer's, or three cycles used up)
  is committed to `port/integration` as `state: escalated`, so `abyss ready` stops offering it
  until a person clears the status file. An agent that dies is *not* recorded: the unit is
  offered again on the next run.
- A slice's own report that it passed is never taken as the gate. Only a run on the merged tree
  counts. (The worker's stop hook, `tools/port-gate`, does not fire for workflow-spawned agents:
  the lib/guid pilot left no `gate.log`. It still works for an agent started directly.)
- Nothing is pushed. `main` moves only when a person merges `port/integration`.
