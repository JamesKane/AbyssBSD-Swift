---
slice: lib/aml#1
state: review
worker: port-worker
cycles: 0
tests: 0 of 0 Rust tests ported (the slice's files hold no #[test]; the crate's tests live in src/tests/ and belong to later slices)
---

Deviations from Rust: listed in the header of each file (Aml.swift, Name.swift, Value.swift,
Namespace.swift, Host.swift, Asm.swift). In short: `Error` is `AmlError` with an inline
`ErrorText` payload (BitwiseCopyable); `Value`, `NameString`, `AmlPath`, `Reference` are
`~Copyable` with an explicit `clone()`; `Asm` is host-only (`#if !hasFeature(Embedded)`);
`UniqueArray` growth traps instead of `try_reserve` -> `NoMemory`. One added in the Embedded
fix: Rust's `Box<Location>` / `Box<Value>` is `Boxed<T>` (Value.swift), a one-element
`UniqueArray`, not `UniqueBox`. Finding (needs a Swift 6.4.0 probe, per CLAUDE.md): in Embedded
mode a `~Copyable` enum that reaches itself through `UniqueBox` (`enum L: ~Copyable { case a;
case b(UniqueBox<L>) }` plus `func f(_ o: consuming L) {}`) drives swift-frontend's
MandatoryPerformanceOptimizations past 16 GB (killed at the 8 GB cap, even at -Onone). The same
shape through `UniqueArray<L>` is fine (117 MB). I did not add `tools/probes/` (outside the slice).
Tests not carried over: none (there are none in this slice's files).
Notes for the reviewer: `Tests/AmlTests/Fixtures/golden.tsv` is Rust's output; I re-ran the
generator from the README against the baseline and it reproduced byte for byte. Swift tests
(29) cover the types and the golden vectors for name parsing, value conversions and the assembler.
