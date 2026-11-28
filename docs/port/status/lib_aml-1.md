---
slice: lib/aml#1
state: ported
worker: port-worker
reviewer: port-reviewer
cycles: 5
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
  `reserve(1)` and throws `noMemory`. (Superseded in Cycle 2: `add` follows Rust's order, slot first, then the reserve.) `Namespace.init` traps on OOM (Rust `vec![root]`).
- `Boxed<T>` is now a typealias of `TryArray<T>` with a `Box::new` init and a `value` accessor
  (UniqueBox stays unused; the recursive `Location`/`Value` blow-up is the known one). Finding, OWED A PROBE by the owner
  (I cannot write `tools/probes`): a `fatalError` path inside an `init` that has built `self` as
  `TryArray<Location>` crashes 6.4.0 Embedded IRGen (`hasValidSignatureForEmbedded` assertion on
  the TryArray deinit). Minimal shape: `struct S: ~Copyable { var a: TryArray<Loc>;
  init(x: Int) { a = TryArray(); if x < 0 { fatalError() } } }` built with `-enable-experimental-feature
  Embedded`; an `init` that delegates to a static factory compiles instead.
  `tools/dev embedded Aml` passes on both arches under the 8G cap.
- `RegionSpace` is `Reportable` (`report(to:)`: case names, `Oem(n)`, `Reserved(n)`).
- `withChildren` borrows the children's span in place (compiles; no allocation).
- Tests: all tests now live in one `@Suite(.serialized)` (`AmlSuite`, extended by each test file)
  because `Heap.failAfter` and `SharedDebug.live` are process-wide and Swift Testing otherwise
  runs tests in parallel (an injected failure hit unrelated tests). 31 tests.
Tests not carried over: none (there are none in this slice's files).
Notes for the reviewer: `Tests/AmlTests/Fixtures/golden.tsv` is Rust's output; I re-ran the
generator from the README against the baseline and it reproduced byte for byte.

Cycle 2 (review): `AmlError.report` now writes text payloads as Rust's `str` Debug (quotes,
escapes; tests pin `Undefined("\\FOO")` and `InvalidValue("field update rule")`). Golden loops
assert their row counts (16, 10, 11). `Host` is `~Copyable`. `Namespace.add` restores Rust's
order (slot first, then the children reserve); a failed children reserve leaves a stray slot as in
Rust, and the old "changes nothing" deviation is gone.

Round 3 (cycles 3): pinned the slots-reserve NoMemory (n == 1, next index 4), listed the dropped
derived Debug impls in Name/Value/Host headers, and added the escape expectation for ErrorText.

Round 4 (cycles 4; owner ruling, ADR-0009 Consequences): `Value.buffer` is `TryArray<UInt8>` and
`Value.package` is `TryArray<Value>` (exec.rs 1306-1310, 1334-1352 `try_reserve` them, lib/aml#3);
`NameString.segs` is `TryArray<NameSeg>` (stream.rs 176-182 `try_reserve_exact`, lib/aml#2). The
reserve sites are not ported here. Decisions: `Value.clone()` of a buffer or package, `toBuffer`'s
own allocation, `NameString.clone()` and `NameString.parse`'s pushes all TRAP on a failed reserve
(Rust's `Vec::clone`/`push` abort; none of them returned `NoMemory`), they do not throw.
`toBuffer` returns `TryArray<UInt8>` (it becomes a `Value.buffer`). `TryArray<Value>` has no `==`
(its `Equatable` needs `Copyable` elements), so `Value ==` compares packages by span. `AmlPath.parse`
copies `n.segs` into the `UniqueArray` `AmlPath.segments`. The Aml.swift deviation note now names
each TryArray and which later slice adds its reserve. Tests: helpers `tryBytes`/`bytes(TryArray)`;
package tests build with `tryAppend` (`TryArray.append` needs a prior reserve). `tools/dev test
abyss-acpi` and `tools/dev embedded Aml` pass under the cap.

Round 5 (cycles 5; review): `Host.transfer` and its default now return `TryArray<UInt8>` (Rust moves
the `Vec` into `Value::Buffer`, interp/field.rs 212-213, 296-297; no copy). Value.swift header
notes corrected (TryArray payloads named; `toBuffer` is a `TryArray`). The Cycle 1 "reserve before
change" sentence is marked superseded.
