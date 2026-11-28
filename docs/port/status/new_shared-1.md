---
slice: new/shared#1
state: review
worker: port-worker
reviewer: port-reviewer
cycles: 1
tests: 10 tests (lifetime patterns, equality, tryCopying failure injection with a negative control, 8-thread x 100 000 clone/drop stress)
---

New work, no Rust source; the design is docs/design/SHARED.md (ADR-0009), started from the probe
in tools/probes/shared-array/.

Differences from the probe, as SHARED.md asks: no public `referenceCount` or `isIdentical`;
`Sendable` only where `Element: Sendable`; allocation through `Heap`; `init(tryCopying:)
throws(AllocError)` (the size computation is overflow-checked and also maps to `.noMemory`);
`init(copying:)` traps on out-of-memory. The live counter is `SharedDebug.live`, host only
(`#if !hasFeature(Embedded)`), updated relaxed.

Decisions:
- `clone` traps if the old count is not in `1...Int.max / 2` (as Arc's abort on overflow).
- A zero-length slice still allocates its header.
- The Embedded client (`EmbeddedClients/Shared/Interp.swift`) is aml-shaped: method deleted
  under its cursor, three field units sharing one connection, and a recursive `Object` enum
  through `Alloc.TryArray` (not `UniqueBox`). It holds no `unsafe`.
- Tests cannot use `#expect` on a `~Copyable` operand, so they bind results to locals first. The
  stress test shares the value through a `final class Holder: Sendable` because a task closure
  cannot capture a noncopyable. The suite is `.serialized` because `Heap.failAfter` and the live
  counter are globals.

Unsafe count: see slice-check (budget 20), each with `// SAFETY:`.
