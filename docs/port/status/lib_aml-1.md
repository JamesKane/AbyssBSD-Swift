---
slice: lib/aml#1
state: review
worker: port-worker
cycles: 1
tests: 0 of 0 Rust tests ported (the slice's files hold no #[test]; the crate's tests live in src/tests/ and belong to later slices)
---

Deviations from Rust: listed in the header of each file (Aml.swift, Name.swift, Value.swift,
Namespace.swift, Host.swift, Asm.swift). In short: `Error` is `AmlError` with an inline
`ErrorText` payload (BitwiseCopyable); `Value`, `NameString`, `AmlPath`, `Reference` are
`~Copyable` with an explicit `clone()`; `Asm` is host-only (`#if !hasFeature(Embedded)`).

Cycle 1 (owner rulings of 2026-11-28, ADR-0009):
- Blob store removed. `Method.data` is `SharedBytes` and `FieldUnit.connection` is `SharedBytes?`;
  both structs are `~Copyable` with `clone()`. Test: a table's blob is freed when its last node
  (method, field unit, and a cloned object) goes (`SharedDebug.live`).
- `Namespace.slots` and each node's `children` are `Alloc.TryArray`; `add` does
  `reserve(1)` and throws `noMemory`. Decision: `add` reserves `children` (and `slots`) BEFORE
  it changes anything, where Rust reserves after it has popped/pushed the slot (which leaves a
  stray slot on failure). The error and its triggers are the same; a failed add changes nothing,
  which the failure-injection test (`Heap.failAfter(0)`, both the children and the slots paths)
  checks. `Namespace.init` traps on OOM (Rust `vec![root]`).
- `Boxed<T>` is now a typealias of `TryArray<T>` with a `Box::new` init and a `value` accessor
  (UniqueBox stays unused; the recursive `Location`/`Value` blow-up is the known one). Finding,
  needs no probe of its own but is worth pinning: a `fatalError` path inside an `init` that has
  built `self` as `TryArray<Location>` crashes 6.4.0 Embedded IRGen (`hasValidSignatureForEmbedded`
  assertion on the TryArray deinit); `init` delegating to a static factory compiles.
  `tools/dev embedded Aml` passes on both arches under the 8G cap.
- `RegionSpace` is `Reportable` (`report(to:)`: case names, `Oem(n)`, `Reserved(n)`).
- `withChildren` borrows the children's span in place (compiles; no allocation).
- Tests: all tests now live in one `@Suite(.serialized)` (`AmlSuite`, extended by each test file)
  because `Heap.failAfter` and `SharedDebug.live` are process-wide and Swift Testing otherwise
  runs tests in parallel (an injected failure hit unrelated tests). 31 tests.
Tests not carried over: none (there are none in this slice's files).
Notes for the reviewer: `Tests/AmlTests/Fixtures/golden.tsv` is Rust's output; I re-ran the
generator from the README against the baseline and it reproduced byte for byte.
