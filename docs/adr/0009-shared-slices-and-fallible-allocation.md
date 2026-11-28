# ADR-0009: shared immutable slices, and fallible allocation

- Status: Proposed (substance decided by the owner, 2026-11-28)
- Date: 2026-11-28

## Context

Two port slices were escalated on 2026-11-28 for the same reason: no sanctioned Swift form existed
for what the Rust code did.

- **`Arc<[u8]>` in `lib/aml`.** PORTING_SPEC §4.4 defers `Arc<T>` to the kernel split, and that ADR
  does not exist yet (ADR-0006 puts the split at S3). The worker substituted a namespace-owned blob
  store. It never freed a blob, tied every byte read to a borrow of the whole namespace, and copied
  earlier tables on each load. The owner rejected it. The same `Arc<[T]>` shape of immutable plain
  data recurs in `kernel/src/proc.rs` (args, path, auxv), `sys/vfs/src/tree.rs`,
  `sys/security/src/lib.rs` and `sys/net/src/bpf/mod.rs` (`Arc<[BpfInsn]>`). None of those uses
  `Weak`, `make_mut`, `get_mut` or `ptr_eq`.
- **`try_reserve` → `Error::NoMemory`.** The baseline has 44 `try_reserve`/`try_reserve_exact`
  calls: 39 on `Vec`, 3 on `VecDeque`, and 2 on fields of `lib/aml`'s interpreter. COLLECTIONS.md
  §2.4 named a `reserve(_:) throws(AllocError)` but did not build one, because 6.4.0's `UniqueArray`
  cannot fail. It grows through stdlib-internal storage, and nothing can adopt a buffer allocated
  elsewhere.
- **What 6.4.0 does on allocation failure** (probe `tools/probes/alloc-failure/`). The Embedded
  runtime's `swift_slowAlloc` is a *weak* definition. It ignores `posix_memalign`'s return code and
  returns whatever it left in the out-pointer, so a failing `posix_memalign` makes growth
  dereference null (a segfault), not trap. An alignment mask of −1 becomes a 16-byte request, so
  `UniqueArray<Int>` asks for 16-byte alignment.

## Decision

1. **Allocation contract.**
   - `posix_memalign` reports failure honestly: it returns `ENOMEM` and never traps.
   - Infallible allocation traps. The kernel runtime (`lib/rt`, S3) provides a *strong*
     `swift_slowAlloc` that calls `posix_memalign` and traps with the message Rust's
     `handle_alloc_error` gives. That is what COLLECTIONS.md §2.4's "plain operations trap" assumed,
     and until `lib/rt` lands, Embedded images keep the weak definition and its null dereference.
   - Fallible allocation goes through one primitive, `Heap.allocate(byteCount:alignment:)` in the
     new lib module `Alloc`. It returns an optional and calls `posix_memalign` directly. The
     runtime contract (ADR-0004) gains no new symbol.
2. **`Alloc`** (`abyss-support`, tier lib, never linked into the loader) holds:
   - `AllocError`;
   - `Heap`, with host-only failure injection for tests;
   - `TryArray<Element: ~Copyable>`, a growable array over storage it owns, with
     `reserve(_:) throws(AllocError)`.

   **Rule:** a Rust `Vec` that is ever `try_reserve`d (or `try_reserve_exact`ed) is a `TryArray` for
   its whole life, not only at the fallible site. `Deque` gains the same `reserve` for the three
   `VecDeque` sites, built on `TryArray`, so `Collections` stays at zero `unsafe`.
   Design: docs/design/ALLOC.md.
3. **`Shared`** (`abyss-support`, tier lib, never linked into the loader) holds
   `SharedArray<Element: BitwiseCopyable>` and `SharedBytes = SharedArray<UInt8>`: Rust's `Arc<[T]>`
   for immutable plain data.
   - Each value is one allocation: an atomic intrusive count, a length, then the elements.
   - The handle is `~Copyable`. `clone()` and `deinit` are `Arc::clone` and `Arc::drop`, with
     Rust's orderings.
   - `init(copying:)` traps on exhaustion, as `Arc::from` aborts; `init(tryCopying:)
     throws(AllocError)` allocates through `Heap`.
   - It carves only immutable shared slices out of the deferred `Arc` decision. General `Arc<T>`
     (`Weak`, `dyn`, interior mutability) stays with the kernel split.

   Design: docs/design/SHARED.md.
4. **Unsafe budgets.** These two modules are where the `unsafe` for this lives, so every porting
   module that uses them keeps its ceiling, which is zero for `lib/aml`. Until `docs/unsafe.tsv`
   lands, the ceilings are 30 for `Alloc` and 20 for `Shared`. Each `unsafe` carries a `// SAFETY:`
   comment.

## Consequences

- `lib/aml#1` reopens. `Method.data` and `FieldUnit.connection` become `SharedBytes`; the blob store
  goes; the two `Namespace.add` growth sites use `TryArray.reserve`.
- The whole-life rule binds the slice that **declares** a type, not the one that grows it. A field
  or payload that any later slice `try_reserve`s is a `TryArray` from its declaring slice on, and
  the later slice only adds the fallible reserve. For `lib/aml#1` (owner ruling, 2026-11-28):
  `Value.buffer`, `Value.package` (grown in `interp/exec.rs`, `lib/aml#3`) and `NameString.segs`
  (grown in `stream.rs`, `lib/aml#2`) are `TryArray`s in #1.
- Every later slice with `Arc<[`…`]>` or `try_reserve` in its Rust waits for `new/shared` or
  `new/alloc` in the plan.
- `lib/rt`'s port must provide the strong, trapping `swift_slowAlloc`. A `selftest` control proves
  that it overrides the weak one.
- `abyss embedded` needs no change: `posix_memalign` and `free` are already in the runtime contract.
